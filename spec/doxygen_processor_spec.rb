require 'nokogiri'
require 'htmlentities'
require_relative '../lib/c_docs/doxygen_processor'

describe Pebble::DoxygenProcessor do
  def href(url)
    node = Nokogiri::XML("<desc><para><ulink url='#{url}'>x</ulink></para></desc>").root
    html = Pebble::DoxygenProcessor.new('basalt').process_description(node, [])
    Nokogiri::HTML.fragment(html).at_css('a')['href']
  end

  it 'points links to the old developer sites at the current page' do
    expect(href('https://developer.getpebble.com/tools/color-picker/#000055'))
      .to eq('/guides/tools-and-resources/color-picker/#000055')
    expect(href('//developer.getpebble.com/tools/color-picker')).to eq('/guides/tools-and-resources/color-picker/')
    expect(href('http://developer.pebble.com/guides/pebble-timeline/')).to eq('/guides/pebble-timeline/')
    expect(href('https://example.com/tools/color-picker/')).to eq('https://example.com/tools/color-picker/')
  end

  it 'updates links written as HTML in the SDK headers' do
    link = '&lt;a href="http://developer.getpebble.com/guides/pebble-timeline/"&gt;x&lt;/a&gt;'
    ["#{link}\n", "#{link} and #{link}\n"].each do |html|
      node = Nokogiri::XML("<desc><para><htmlonly>#{html}</htmlonly></para></desc>").root
      out = Pebble::DoxygenProcessor.new('basalt').process_description(node, [])
      expect(out).to include('href="/guides/pebble-timeline/"')
      expect(out).not_to include('getpebble')
    end
  end
end
