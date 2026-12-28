# frozen_string_literal: true

require "importmap/javascript_lexer"

# Decides whether a downloaded ESM file can stand alone as the single file an
# import map entry points at. A vendored package is exactly one file served
# under a digested asset path, so anything the file expects to find beside
# itself — a sibling module, a worker script, a wasm binary, its own directory
# via import.meta.url — resolves to a 404 in the browser.
#
# Like Importmap::EsmRun::IMPORT_REGEXP this reads the source with regexes
# rather than parsing JavaScript, so the same text inside a string still counts.
# It is deliberately the cautious direction: a false positive keeps a working
# remote pin, and `pin --vendor` is the escape hatch. Every judgement call here
# leans that way, because the two mistakes are not equal — a package wrongly
# kept remote still works, a package wrongly vendored 404s in production.
class Importmap::ModuleInspector
  # `from "./x"`, `from '../x'`, a bare `import "./x"` and a dynamic
  # `import("./x")`. Anchored on the keyword, and the lookbehind keeps
  # `obj.import(` and identifiers ending in `import` out.
  RELATIVE_IMPORT_REGEXP = /(?<![\w.$])(?:from|import)\s*\(?\s*["']\.{1,2}\//.freeze # :nodoc:
  # import() of anything but a string literal: the specifier is computed at
  # runtime, so what it resolves to can't be known here, let alone vendored.
  # The whitespace lives inside the lookahead on purpose: as `import\s*\(\s*`
  # followed by a negative lookahead, `\s*` backtracks to zero and the lookahead
  # then reads the space rather than the quote, so `import( "crypt" )` reads as
  # computed.
  COMPUTED_IMPORT_REGEXP = /(?<![\w.$])import\s*\((?!\s*["'][^"']*["']\s*[),])/.freeze # :nodoc:
  # A worker is fetched as its own top-level script and never goes through the
  # import map, so its URL has to exist on its own.
  # The qualifier group catches `new window.Worker(…)` and `new self.Worker(…)`;
  # it needs the dot, so `new WorkerPool(…)` is still left alone.
  WORKER_REGEXP = /(?<![\w.$])new\s+(?:[\w$]+\s*\.\s*)*(?:Shared)?Worker\s*\(/.freeze # :nodoc:
  # import.meta.url is the file's own digested asset path, which is not the
  # directory the package's other files were published to.
  IMPORT_META_URL_REGEXP = /(?<![\w.$])import\s*\.\s*meta\s*\.\s*url\b/.freeze # :nodoc:
  # A .wasm binary is fetched at runtime by a path the package computes; it is
  # never part of the JavaScript file that names it. Template literals count —
  # the path is usually built from a base — and so does a cache-busting query
  # or a fragment after the extension.
  WASM_REGEXP = /(["'`])[^"'`\n]*\.wasm(?:[?#][^"'`\n]*)?\1/.freeze # :nodoc:

  # In precedence order: the first one that matches is the reason reported, and
  # relative imports come first because they are both the commonest cause and
  # the one an app developer can act on.
  PATTERNS = {
    "relative imports" => RELATIVE_IMPORT_REGEXP,
    "dynamic imports"  => COMPUTED_IMPORT_REGEXP,
    "workers"          => WORKER_REGEXP,
    "import.meta.url"  => IMPORT_META_URL_REGEXP,
    "wasm"             => WASM_REGEXP
  }.freeze # :nodoc:

  # An ESM statement, in every spelling a published bundle uses: `import "x"`,
  # `import a from "b"`, `import a, {b} from "c"`, `import{a}from"b"`,
  # `export{a}`, `export * from "b"`, `export default`, and `export` in front
  # of a declaration. The lookbehind keeps `obj.import(` and `reimport` out;
  # the space the identifier form insists on keeps lodash's `importsKeys,` out,
  # which the `exports` of a UMD wrapper needs no help with.
  ESM_STATEMENT_REGEXP = /
    (?<![\w.$])
    (?:
      import\s*["'{*] | import\s+[\w$]+\s*(?:,|\bfrom\b) |
      export\s*(?:[{*]|\b(?:default|var|let|const|function|class|async)\b)
    )
  /x.freeze # :nodoc:
  # What a CommonJS, AMD or UMD bundle says instead: it assigns to an
  # `exports`, it requires or defines, or it sniffs for the loader it is
  # running under. None of these is
  # proof on its own — an ESM file may well mention `require(` — so they only
  # decide a file that declares no exports of its own, where the only mistake
  # they can make is sending a package on to the next CDN.
  #
  # The loader sniff has to be here because the assignment often isn't:
  # lodash reaches its `exports` through `freeModule.exports`, and spells
  # `module.exports` out only in a comment, which is stripped before any of
  # this is read.
  COMMONJS_REGEXP = /
    (?<![\w.$])(?:module\s*\.\s*exports|exports\s*(?:\.\s*[\w$]+|\[[^\]]+\])\s*=|require\s*\(|define\s*\(|typeof\s+(?:exports|module|define)\s*[!=]=) |
    \.\s*exports\s*=
  /x.freeze # :nodoc:

  attr_reader :source

  # The source as it would be written to vendor/javascript: after an esm.run
  # bundle's imports have been rewritten to bare specifiers, before minifying.
  def initialize(source)
    @source = source.to_s
  end

  # Every pattern the source matches, in precedence order.
  def reasons
    @reasons ||= PATTERNS.filter_map { |reason, regexp| reason if code.match?(regexp) }
  end

  def reason
    reasons.first
  end

  def vendorable?
    reasons.empty?
  end

  # Whether the file is something an import map entry can resolve to: it says
  # what it exports, or at least never says it is CommonJS. A UMD bundle loaded
  # as a module runs and exports nothing, so `import x from "pkg"` fails to
  # link — "The requested module does not provide an export named 'default'" —
  # and takes every module that imported it down too, in the browser only.
  #
  # The two halves read different text, each in the direction that keeps a
  # non-module out. An import statement counts only outside a string literal
  # and outside a line comment, because a bundle that ships a usage example in
  # either is still CommonJS; a `module.exports` counts wherever it appears,
  # because a UMD wrapper hidden in a string is a UMD wrapper.
  def es_module?
    statements.match?(ESM_STATEMENT_REGEXP) || !code.match?(COMMONJS_REGEXP)
  end

  # The source with its block comments discounted: what every pattern above is
  # matched against, and what Importmap::PackageGraph reads its specifiers out
  # of, so the crawl follows exactly the imports this class counted.
  def code
    @code ||= without_block_comments
  end

  # #code with its line comments discounted too, for Importmap::ImportScanner:
  # prose such as `// e.g. 'en' from 'en-US'` reads as an import otherwise.
  # Strings and regex literals are still consumed whole first, so the `//` of
  # `"https://…"` or `/\/\//` never opens a comment.
  def code_without_line_comments
    @code_without_line_comments ||= without_block_comments(line_comments: true)
  end

  private
    def statements
      @statements ||= without_block_comments(statements_only: true)
    end

    # Block comments are discounted before anything is matched. A published
    # bundle is full of `/** @typedef {import('./slide.js').Slide} Slide */` —
    # type annotations naming files the package never loads, which would
    # otherwise keep a self-contained package remote; photoswipe alone carries
    # 76 of them.
    #
    # JavascriptLexer decides what is a comment, because a `/\*.*?\*/` run
    # over the source reads a `"/*"` inside a string as an opener and swallows
    # the code up to the next `*/` — and an `import "./sibling.js"` swallowed
    # there is precisely the 404 this class exists to catch.
    #
    # With +statements_only+ the line comments go too, and every literal is
    # emptied rather than kept — its delimiters stay, so `import "x"` still
    # reads as an import statement while the text inside it stops being read
    # as code at all. With +line_comments+ alone they go but literals are
    # kept, for the import scanner.
    def without_block_comments(statements_only: false, line_comments: statements_only)
      tokens.each_with_object(+"") do |token, kept|
        case token.kind
        when :block_comment then next
        when :line_comment  then kept << token.text unless line_comments
        when :literal       then kept << (statements_only ? token.text[0, 1] * 2 : token.text)
        else kept << token.text
        end
      end
    end

    def tokens
      @tokens ||= Importmap::JavascriptLexer.new(source).tokens
    end
end
