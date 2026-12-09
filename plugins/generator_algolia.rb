# Copyright 2025 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

require 'htmlentities'
require 'nokogiri'
require 'algolia'
require 'slugize'
require 'dotenv'
require 'securerandom'
require 'digest'
require 'json'
require 'net/http'

module Jekyll
  class GeneratorAlgolia < Generator
    # Do this last so everything else has been processed already.
    priority :lowest

    def initialize(_config)
      Dotenv.load
    end

    # Records go to Meilisearch (the site's search, MEILI_*) and to Algolia
    # (ALGOLIA_*, the browser's fallback); either can be left unconfigured.
    def generate(site)
      @site = site
      algolia = get_config
      meili = meili_config
      return if algolia.nil? && meili.nil?

      @random_code = random_code
      records = all_records
      write_meili(meili, records) if meili
      write_algolia(algolia, records) if algolia
    end

    private

    def env_var_defined?(var)
      @site.config[var].nil? || @site.config[var].empty?
    end

    def get_config
      if env_var_defined?('algolia_app_id')
        Jekyll.logger.warn(
          'Config Warning:',
          'You did not provide a ALGOLIA_APP_ID environment variable. Skipping search index generation.'
        )
        return nil
      end
      if env_var_defined?('algolia_api_key')
        Jekyll.logger.warn(
          'Config Warning:',
          'You did not provide a ALGOLIA_API_KEY environment variable. Skipping search index generation.'
        )
        return nil
      end
      if env_var_defined?('algolia_prefix')
        Jekyll.logger.warn(
          'Config Warning:',
          'You did not provide a ALGOLIA_PREFIX environment variable. Skipping search index generation.'
        )
        return nil
      end

      {
        'app_id' => @site.config['algolia_app_id'],
        'api_key' => @site.config['algolia_api_key'],
        'prefix' => @site.config['algolia_prefix']
      }
    end

    # [{ index: 'guides', body: {...} }, ...]; the index name gets each
    # engine's prefix when written.
    def all_records
      [].concat(generate_blog_posts,
                generate_guides,
                generate_community_resources,
                generate_documentation,
                generate_none_guide_guides,
                generate_other).compact
    end

    def write_algolia(config, records)
      @prefix = config['prefix']
      @client = Algolia::SearchClient.create(config['app_id'], config['api_key'])
      setup_indexes
      requests = records.map do |record|
        Algolia::Search::MultipleBatchRequest.new(
          action: 'addObject', index_name: "#{@prefix}#{record[:index]}", body: record[:body]
        )
      end
      @client.multiple_batch(Algolia::Search::BatchParams.new(requests: requests))
      delete_stale
    end

    # Records are added with this build's random code; anything left in an
    # index with another code belongs to a page that no longer exists.
    def delete_stale
      @site.data['search_indexes'].each_key do |name|
        @client.delete_by(
          "#{@prefix}#{name}",
          Algolia::Search::DeleteByParams.new(filters: "NOT randomCode:#{@random_code}")
        )
      end
    end

    def random_code
      SecureRandom.hex
    end

    def setup_indexes
      @site.data['search_indexes'].each do |name, properties|
        unless properties['settings'].nil?
          @client.set_settings("#{@prefix}#{name}", Algolia::Search::IndexSettings.new(properties['settings']))
        end
      end
    end

    def generate_documentation
      return [] if @site.data['docs'].nil?

      @site.data['docs'][:symbols].map do |item|
        next if item[:language] == 'c_preview'

        if item[:summary].nil? || item[:summary].strip.empty?
          Jekyll.logger.warn(
            'Search Warning:',
            "There was no summary for the symbol '#{item[:name]}' in #{item[:language]}."
          )
        end

        {
          index: 'documentation',
          body: {
            'objectID' => item[:url],
            'title' => item[:name],
            'splitTitle' => item[:name].split(/(?=[A-Z])/).join(' '),
            'url' => item[:url],
            'summary' => item[:summary],
            'kind' => item[:kind],
            'language' => item[:language],
            'type' => 'documentation',
            'ranking' => doc_language_rank[item[:language]] * 1000,
            'randomCode' => @random_code
          }
        }
      end.compact
    end

    def generate_community_resources
      resources = %w[community_tools community_apps community_libraries]

      resources.flat_map do |type|
        collection = @site.collections[type]
        return [] if collection.nil?

        collection.docs.map do |resource|
          {
            index: 'community-resources',
            body: {
              'objectID' => resource.url,
              'title' => resource.data['name'],
              'url' => resource.url,
              'content' => HTMLEntities.new.decode(resource.get_output),
              'resourceType' => type,
              'type' => 'community resource',
              'randomCode' => @random_code
            }
          }
        end
      end
    end

    def generate_blog_posts
      @site.posts.docs.flat_map do |post|
        # Calculate the age of the post so we can prioritise newer posts
        # over older ones.
        # NOTE: post.date is actually a Time object, despite its name
        age = (Time.now - post.date).round
        author = post.data['author']

        post.get_sections.map do |section|
          # Ignore sections without any contents.
          next if section[:contents].strip.empty?

          url = section[:title].nil? ? post.url : "#{post.url}##{section[:title].slugize}"

          {
            index: 'blog-posts',
            body: {
              'objectID' => url,
              'title' => post.data['title'],
              'sectionTitle' => section[:title],
              'url' => url,
              'urlDisplay' => post.url,
              'author' => author,
              'content' => HTMLEntities.new.decode(section[:contents]),
              'posted' => post.date,
              'age' => age,
              'type' => 'blog post',
              'randomCode' => @random_code
            }
          }
        end
      end
    end

    def generate_guides
      return [] if @site.collections['guides'].nil?

      @site.collections['guides'].docs.flat_map do |guide|
        group = @site.data['guides'][guide.data['guide_group']]
        unless group.nil? || group['subgroups'].nil? || guide.data['guide_subgroup'].nil?
          subgroup = group.nil? ? '' : group['subgroups'][guide.data['guide_subgroup']]
        end

        guide.get_sections.map do |section|
          url = section[:title].nil? ? guide.url : "#{guide.url}##{section[:title].slugize}"

          {
            index: 'guides',
            body: {
              'objectID' => url,
              'title' => guide.data['title'],
              'sectionTitle' => section[:title],
              'splitSectionTitle' => split_camel_case(section[:title]),
              'url' => url,
              'urlDisplay' => guide.url,
              'content' => HTMLEntities.new.decode(section[:contents]),
              'group' => group.nil? ? '' : group['title'],
              'subgroup' => subgroup.nil? ? '' : subgroup['title'],
              'type' => 'guide',
              'randomCode' => @random_code
            }
          }
        end
      end
    end

    def generate_none_guide_guides
      gs_pages = @site.pages.select { |page| page.data['search_index'] }

      gs_pages.flat_map do |page|
        page_sections(page).map do |section|
          anchor = section[:id] || section[:title]&.slugize
          url = anchor.nil? ? page.url : "#{page.url}##{anchor}"

          {
            index: 'guides',
            body: {
              'objectID' => url,
              'title' => page.data['title'],
              'sectionTitle' => section[:title],
              'splitSectionTitle' => split_camel_case(section[:title]),
              'url' => url,
              'urlDisplay' => page.url,
              'content' => HTMLEntities.new.decode(section[:contents]),
              'group' => page.data['search_group'],
              'subgroup' => page.data['sub_group'],
              'type' => 'not-guide',
              'randomCode' => @random_code
            }
          }
        end
      end
    end

    # Pages whose content is already HTML (the imported PebbleOS docs) are
    # split on headings here; get_sections only understands Markdown.
    def page_sections(page)
      return page.get_sections unless page.data['search_html']

      sections = []
      current = { title: nil, contents: [] }
      selector = '//h2|//h3|//h4|//p|//li[not(p)]|//td[not(p)]|//dt|//dd[not(p)]'
      Nokogiri::HTML(page.content).xpath(selector).each do |node|
        if node.name.start_with?('h')
          sections << current
          # Sphinx puts the anchor on the <section> around the heading.
          current = { title: node.text.sub('¶', '').strip, id: node.parent['id'], contents: [] }
        else
          current[:contents] << node.text.strip
        end
      end
      sections << current
      sections.map { |section| section.merge(contents: section[:contents].join("\n")) }
    end

    def generate_other
      @site.data['search-other'].map do |other|
        {
          index: 'other',
          body: {
            'objectID' => other['id'],
            'title' => other['title'],
            'url' => other['url'],
            'content' => other['description'],
            'randomCode' => @random_code
          }
        }
      end
    end

    def meili_config
      vars = %w[meili_url meili_write_key meili_prefix]
      return nil if vars.any? { |var| env_var_defined?(var) }

      vars.to_h { |var| [var.delete_prefix('meili_'), @site.config[var]] }
    end

    # Settings, then every record, then (once those succeeded) delete the
    # records an earlier build left behind. A failure is logged as a CI
    # error but never fails the build: a search outage must not block docs.
    def write_meili(config, records)
      @meili = config
      prefix = config['prefix']
      indexes = @site.data['search_indexes']
      synonyms = @site.data['search_synonyms'] || {}
      tasks = indexes.map do |name, properties|
        meili = properties['meili'] || {}
        settings = meili.merge(
          'synonyms' => synonyms.merge(meili['synonyms'] || {}),
          'filterableAttributes' => ['randomCode'],
          'pagination' => { 'maxTotalHits' => 10_000 }
        )
        meili(Net::HTTP::Patch, "/indexes/#{prefix}#{name}/settings", settings)['taskUid']
      end
      by_index = records.group_by { |record| record[:index] }
      by_index.each do |name, list|
        docs = list.map { |r| r[:body].merge('id' => Digest::SHA1.hexdigest(r[:body]['objectID'].to_s)) }
        docs.each_slice(500) do |batch|
          tasks << meili(Net::HTTP::Post, "/indexes/#{prefix}#{name}/documents?primaryKey=id", batch)['taskUid']
        end
      end
      meili_wait(tasks)

      stale_filter = "randomCode != \"#{@random_code}\""
      deletes = indexes.keys.filter_map do |name|
        # Search counts one record per distinct value, so count the new ones the same way.
        distinct = indexes[name].dig('meili', 'distinctAttribute')
        fresh = by_index.fetch(name, []).map { |r| distinct ? r[:body][distinct] : r }.uniq.size
        stale = meili(Net::HTTP::Post, '/multi-search',
                      { queries: [{ indexUid: "#{prefix}#{name}", q: '', limit: 0, filter: stale_filter }] }
                     )['results'][0]['estimatedTotalHits']
        if stale > fresh
          meili_error("#{prefix}#{name}: kept #{stale} old records, this build only made #{fresh}")
          next
        end
        meili(Net::HTTP::Post, "/indexes/#{prefix}#{name}/documents/delete", { filter: stale_filter })['taskUid']
      end
      meili_wait(deletes)
      Jekyll.logger.info('Search:', "Meilisearch: #{records.size} records in #{by_index.size} indexes")
    rescue StandardError => e
      meili_error("indexing failed: #{e.message}")
    end

    def meili_error(message)
      Jekyll.logger.error('Search:', "Meilisearch #{message}")
      puts "::error title=Meilisearch search index::#{message}" if ENV['GITHUB_ACTIONS']
    end

    def meili(method, path, body = nil)
      uri = URI("#{@meili['url']}#{path}")
      request = method.new(uri, 'Authorization' => "Bearer #{@meili['write_key']}",
                                'Content-Type' => 'application/json')
      request.body = JSON.generate(body) unless body.nil?
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                                     open_timeout: 15, read_timeout: 60) do |http|
        http.request(request)
      end
      raise "#{method::METHOD} #{path}: HTTP #{response.code} #{response.body.to_s[0, 300]}" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    end

    def meili_wait(uids, timeout: 900)
      return if uids.empty?

      deadline = Time.now + timeout
      loop do
        tasks = meili(Net::HTTP::Get, "/tasks?limit=#{uids.size}&uids=#{uids.join(',')}")['results']
        failed = tasks.find { |task| %w[failed canceled].include?(task['status']) }
        raise "task #{failed['uid']} #{failed['status']}: #{failed.dig('error', 'message')}" if failed
        return if tasks.size == uids.size && tasks.all? { |task| task['status'] == 'succeeded' }
        raise "tasks not done after #{timeout}s" if Time.now > deadline

        sleep 2
      end
    end

    # "ActionBarLayer" -> "Action Bar Layer", so "action bar" finds it.
    def split_camel_case(text)
      text&.gsub(/([a-z0-9])([A-Z])/, '\\1 \\2')
    end

    def doc_language_rank
      {
        'c' => 10,
        'pebblekit_js' => 8,
        'pebblekit_android' => 6,
        'pebblekit_ios' => 4
      }
    end
  end
end
