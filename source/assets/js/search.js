/**
 * Copyright 2025 Google LLC
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

/* export SearchResults */
/* export Search */

function SearchResults(results, type, limit) {
  this.results = results;
  this.type = type;
  this.limit = limit;
};

SearchResults.prototype.render = function($container) {
  this.results.hits.splice(this.limit, this.results.hits.length);
  this.results.hits.forEach(processResult.bind(this));
  var $resultGroup = $(Handlebars.templates['quicksearch-result-group']({
    title: this.type.title,
    results: this.results.hits
  }));
  $container.append($resultGroup);
};

function processResult(result) {
  if (result._snippetResult && result._snippetResult.content) {
    result.summary = result._snippetResult.content.value;
  }
  else if (result._snippetResult && result._snippetResult.summary) {
    result.summary = result._snippetResult.summary.value;
  }
  if (this.type.section) {
    result.section = this.type.section(result).join(' &middot; ');
  }
  else {
    result.section = '';
  }
}

// Meilisearch (config.meili) answers; Algolia is the fallback when it fails.
function Search(config) {
  if (config.meili && config.meili.url && config.meili.key && config.meili.prefix) {
    this.meili = config.meili;
  }
  if (config.appId && config.apiKey && config.prefix) {
    this.client = new AlgoliaSearch(config.appId, config.apiKey, { method: 'https' });
    this.prefix = config.prefix;
  }
  if (!this.meili && !this.client) {
    console.warn("Search environment variables not configured - search disabled");
    return;
  }

  this.searchNumber = 0;
  this.lastQuery = null;
  this.searchOptions = config.options;
}

heir.inherit(Search, EventEmitter);

Search.indexes = {
  'guides': {
    title: 'Guides',
    cssClass: 'guides',
    section: function (hit) {
      var section = [ hit.group ];
      if (hit.subgroup && hit.subgroup.length) {
        section.push(hit.subgroup);
      }
      if (hit.sectionTitle) {
        section.push(hit.sectionTitle);
      }
      return section;
    }
  },
  'documentation': {
    title: 'Documentation',
    cssClass: 'docs',
    section: function (hit) {
      return [ hit.language ]
    }
  },
  'blog-posts': {
    title: 'Blog Posts',
    cssClass: 'more',
    section: function (hit) {
      var dateString = hit.posted.split(" ")[0];
      if (!dateString) return "Invalid Date";

      var section = [ moment(dateString).format('MMM DD YYYY') ];
      if (hit.sectionTitle) {
        section.push(hit.sectionTitle);
      }
      return section;
    }
  },
  'examples': {
    title: 'Examples',
    cssClass: 'more',
  },
  'other': {
    title: 'Other',
    cssClass: 'other'
  }
};

Search.prototype.search = function (query) {
  if (!this.meili && !this.client) return;

  if (query === this.lastQuery) {
    return;
  }
  this.lastQuery = query;
  // Bumped before clearing too, so a late answer can't reopen the results.
  this.searchNumber += 1;
  var thisNumber = this.searchNumber;
  if (query.length <= 2) {
    this.emitEvent('clear');
    return;
  }
  if (!this.meili) {
    this.searchAlgolia(query, thisNumber);
    return;
  }
  this.searchMeili(query).then(function (results) {
    if (thisNumber === this.searchNumber) {
      this.emitEvent('results', [ results ]);
    }
  }.bind(this), function (err) {
    if (thisNumber !== this.searchNumber) return;
    console.warn('Meilisearch failed, using Algolia', err);
    if (this.client) {
      this.searchAlgolia(query, thisNumber);
    } else if (thisNumber === this.searchNumber) {
      this.emitEvent('error', [ err ]);
    }
  }.bind(this));
};

// Results in the shape of Algolia's, keyed by index type, empty ones left out.
Search.prototype.searchMeili = function (query) {
  return Promise.resolve().then(function () {
    return this.searchMeiliNow(query);
  }.bind(this));
};

// Highlight markers outside HTML: the text is escaped first, then they
// become the highlight span (Meilisearch does not escape _formatted).
var HL_PRE = '\uE000';
var HL_POST = '\uE001';

function highlightedHtml(text) {
  return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;')
    .split(HL_PRE).join('<span class="search__result__highlight">')
    .split(HL_POST).join('</span>');
}

Search.prototype.searchMeiliNow = function (query) {
  var meili = this.meili;
  var controller = new AbortController();
  setTimeout(function () { controller.abort(); }, 2500);
  var strategy = meili.strategy || 'all';
  // Algolia's removeWordsIfNoResults 'firstWords': Meilisearch drops words
  // from the end, so reverse them (404 page: the last path segment matters).
  if (strategy === 'firstWords') {
    query = query.split(/\s+/).reverse().join(' ');
    strategy = 'last';
  }
  var types = Object.keys(Search.indexes);
  var run = function (strategy) {
    var queries = types.map(function (type) {
      return {
        indexUid: meili.prefix + type,
        q: query,
        limit: meili.limit || 8,
        matchingStrategy: strategy,
        attributesToCrop: [ 'content', 'summary' ],
        cropLength: 40,
        attributesToHighlight: [ 'content', 'summary' ],
        highlightPreTag: HL_PRE,
        highlightPostTag: HL_POST
      };
    });
    return fetch(meili.url + '/multi-search', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'Authorization': 'Bearer ' + meili.key },
      body: JSON.stringify({ queries: queries }),
      signal: controller.signal
    }).then(function (response) {
      if (!response.ok) throw new Error('Meilisearch HTTP ' + response.status);
      return response.json();
    });
  };
  var toResults = function (content) {
    var results = {};
    content.results.forEach(function (result, i) {
      if (result.hits.length === 0) return;
      results[types[i]] = {
        index: result.indexUid,
        hits: result.hits.map(function (hit) {
          var formatted = hit._formatted || {};
          hit._snippetResult = {};
          if (formatted.content) hit._snippetResult.content = { value: highlightedHtml(formatted.content) };
          if (formatted.summary) hit._snippetResult.summary = { value: highlightedHtml(formatted.summary) };
          return hit;
        })
      };
    });
    return results;
  };
  // Every word must match, as with Algolia; only when nothing does are
  // trailing words dropped ('last' does that from the start).
  return run(strategy).then(function (content) {
    var results = toResults(content);
    if (Object.keys(results).length || strategy === 'last') return results;
    return run('last').then(toResults);
  });
};

Search.prototype.searchAlgolia = function (query, thisNumber) {
  this.client.startQueriesBatch();
  Object.keys(Search.indexes).forEach(function (type) {
    this.client.addQueryInBatch(this.prefix + type, query, this.searchOptions);
  }.bind(this));
  this.client.sendQueriesBatch(function (success, content) {
    if (thisNumber !== this.searchNumber) {
      return;
    }
    if (! success) {
      this.emitEvent('error', [ new Error('Algolia responded with a failure event.') ]);
      return;
    }
    if (! content.results) {
      this.emitEvent('error', [ new Error('No results returned from Algolia.') ]);
      return;
    }
    var results = {};
    content.results.forEach(function (result) {
      if (result.hits.length > 0) {
        var index = result.index.replace(this.prefix, '');
        results[index] = result;
      }
    }.bind(this));
    this.emitEvent('results', [ results ]);
  }.bind(this));
};
