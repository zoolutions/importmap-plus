# frozen_string_literal: true

require "test_helper"
require "importmap/import_scanner"

class Importmap::ImportScannerTest < ActiveSupport::TestCase
  test "a default import" do
    assert_equal [ [ "lit", :static ] ], scan(%(import Lit from "lit";))
  end

  test "a named import" do
    assert_equal [ [ "lit/decorators.js", :static ] ], scan(%(import { customElement } from "lit/decorators.js";))
  end

  test "a namespace import" do
    assert_equal [ [ "lit", :static ] ], scan(%(import * as lit from 'lit'))
  end

  test "a default and named import together" do
    assert_equal [ [ "lit", :static ] ], scan(%(import Lit, { html } from "lit";))
  end

  test "a bare side-effect import" do
    assert_equal [ [ "./polyfill.js", :static ] ], scan(%(import "./polyfill.js";))
  end

  test "a minified import with no spaces" do
    assert_equal [ [ "lit", :static ] ], scan(%(import{html}from"lit";))
  end

  test "a re-export" do
    assert_equal [ [ "./enums.js", :static ] ], scan(%(export { top, bottom } from "./enums.js";))
  end

  test "a star re-export" do
    assert_equal [ [ "@popperjs/core", :static ] ], scan(%(export * from "@popperjs/core";))
  end

  test "a dynamic import of a string literal" do
    assert_equal [ [ "./chunk.js", :dynamic ] ], scan(%(const m = await import("./chunk.js");))
  end

  test "a dynamic import padded with whitespace" do
    assert_equal [ [ "lit", :dynamic ] ], scan(%(import( "lit" )))
  end

  test "a computed dynamic import is ignored" do
    assert_equal [], scan(%(const m = await import(name);))
  end

  test "a template-literal dynamic import is ignored" do
    assert_equal [], scan("const m = await import(`./locales/${lang}.js`);")
  end

  test "imports come back in source order, static and dynamic together" do
    source = <<~JS
      import "./a.js";
      import b from "b";
      const c = await import("./c.js");
      export * from "d";
    JS

    assert_equal [ [ "./a.js", :static ], [ "b", :static ], [ "./c.js", :dynamic ], [ "d", :static ] ], scan(source)
  end

  test "every specifier is reported, including a repeat" do
    assert_equal [ [ "lit", :static ], [ "lit", :static ] ],
      scan(%(import { html } from "lit";\nimport { css } from "lit";))
  end

  test "an import inside a block comment is not read" do
    assert_equal [], scan(%(/** @typedef {import('./slide.js').Slide} Slide */))
  end

  test "an object property named from is not an import" do
    assert_equal [], scan(%({ from: "./a.js", to: "./b.js" }))
  end

  test "a method called import is not an import" do
    assert_equal [], scan(%(loader.import("./a.js"); reimport("./b.js");))
    [ "loader./* lazily */import", "loader. import", "loader. /* lazily */ import", "l1.// lazily\nimport", "f()?. import", "1.. import" ].each do |call|
      assert_equal [], scan(%(#{call}("./a.js"))), call
    end
  end

  test "an import after a number that ends in a dot is read" do
    assert_equal [ [ "lit", :static ] ], scan(%(const a = 1.\nimport "lit"))
  end

  test "the escapes in a specifier are decoded" do
    assert_equal [ [ "./café.js", :static ] ], scan('import "./caf\\u00e9.js"')
    assert_equal [ [ "./a.js", :dynamic ] ], scan('import("\\x2e\\/\\u{61}.js")')
    assert_equal [ [ "./😀.js", :static ] ], scan('import "./\\ud83d\\ude00.js"')
    assert_equal [ [ "./it's.js", :static ] ], scan("import './it\\'s.js'")
    assert_equal [ [ "./\\u0061.js", :static ] ], scan('import "./\\\\u0061.js"')
    assert_equal [ [ "./ab.js", :static ] ], scan("import './a\\\nb.js'")
    assert_equal [ [ "./ab.js", :static ] ], scan("import './a\\\r\nb.js'")
  end

  test "a string whose escapes name no module is ignored" do
    assert_equal [], scan('import "./a\\nb.js"')
    assert_equal [], scan('import "\\u0020"')
    assert_equal [], scan('import "./a\\x00.js"')
  end

  test "an escape that is no character is read as the replacement character" do
    [ 'import "./\\ud83d.js"', 'import "./\\u{ffffff}.js"' ].each do |source|
      assert_equal [ [ "./\uFFFD.js", :static ] ], scan(source).map { |specifier, kind| [ specifier.squeeze("\uFFFD"), kind ] }
    end
  end

  test "import.meta.url is not an import" do
    assert_equal [], scan(%(const here = import.meta.url;))
  end

  test "an import in a line comment is not read" do
    assert_equal [], scan(%(return htmlLang.split("-")[0] // Extract base locale (e.g., 'en' from 'en-US')))
    assert_equal [], scan(%(// Distinguish "still typing" (too short) from "not a number". This is also))
  end

  test "an import after a line comment on the next line is read" do
    assert_equal [ [ "lit", :static ] ], scan(%(// the templating library\nimport { html } from "lit";))
  end

  test "an import followed by a line comment is read" do
    assert_equal [ [ "lit", :static ] ], scan(%(import { html } from "lit"; // templates))
  end

  test "a URL in a string does not hide the import after it" do
    assert_equal [ [ "lit", :static ] ], scan(%(const cdn = "https://cdn.example.com/";import{html}from"lit";))
  end

  test "a slash pair in a regex literal does not hide the import after it" do
    assert_equal [ [ "lit", :static ] ], scan(%(const re = /\\/\\//g;import{html}from"lit";))
  end

  test "prose in a template literal is not an import" do
    source = 'console.warn(`[TurboPower] The "${e}" CSS class provided in the "from" attribute for the "replace_css_class" action was not found`)'

    assert_equal [], scan(source)
    assert_equal [], scan('console.warn(`[TurboPower] no "from" or "to" class provided for Turbo Streams operation`)')
  end

  test "an import statement built in a template literal is not an import" do
    assert_equal [], scan('const wrapper = `await import("${url}");`;')
    assert_equal [], scan('s(void 0,`import * as m from "`+(this||_global).path+`"; goog.Dependency.callback_("`)')
  end

  test "a string that happens to be the word import is not an import" do
    assert_equal [], scan(%(this.executeType=getStringOption(e.executeType,["import","remerge"])))
  end

  test "a string ending in from is not joined to the string after it" do
    assert_equal [], scan(%(const d={a:"Pick one to choose from",b:"x"};))
    assert_equal [], scan(%(const d={a:'Pick one to choose from',b:'x'};))
    assert_equal [], scan(%(const s = "use import" + "x"))
  end

  test "text inside a literal is not an import, whatever it spells out" do
    assert_equal [], scan(%(const example = "import { html } from 'lit'";))
    assert_equal [], scan(%(const example = 'import("./lazy.js")';))
    assert_equal [], scan("`from ${a}`")
    assert_equal [], scan("const example = `import { html } from 'lit'`;")
    assert_equal [], scan(%(const re = /import "lit"/;))
  end

  test "an import after a string that mentions one is read" do
    assert_equal [ [ "./a.js", :static ], [ "x", :static ], [ "./lazy.js", :dynamic ] ],
      scan(%(const s="choose from";import a from"./a.js";export*from"x";import("./lazy.js")))
  end

  test "a specifier holding the other kind of quote is read whole" do
    assert_equal [ [ "./it's.js", :static ] ], scan(%(import "./it's.js";))
    assert_equal [ [ "./it's.js", :dynamic ] ], scan(%(import("./it's.js")))
  end

  test "a comment between the parts of an import is stepped over" do
    assert_equal [ [ "./lazy.js", :dynamic ] ], scan(%(import(/* webpackChunkName: "lazy" */ "./lazy.js")))
    assert_equal [ [ "lit", :static ] ], scan(%(import a from /* the library */ "lit"))
    assert_equal [ [ "lit", :static ] ], scan(%(import a/* the library */from"lit"))
  end

  test "a division on the same line does not hide an import" do
    assert_equal [ [ "./x.js", :static ] ], scan(%(const r={a:1}/2;import"./x.js";const q=4/2))
    assert_equal [ [ "./x.js", :static ] ], scan(%(const of=4;const y=of/2;import"./x.js";const q=4/2))
  end

  test "an import with attributes or options is read" do
    assert_equal [ [ "./a.json", :static ] ], scan(%(import a from "./a.json" with { type: "json" };))
    assert_equal [ [ "./a.json", :dynamic ] ], scan(%(import("./a.json", { with: { type: "json" } })))
  end

  test "a specifier put together at runtime is ignored" do
    assert_equal [], scan(%(import("./locales/" + lang)))
    assert_equal [], scan('import(`./${"locales"}`)')
  end

  test "an import inside a template's interpolation is read, in source order" do
    assert_equal [ [ "a", :static ], [ "./b.js", :dynamic ], [ "./c.js", :dynamic ], [ "d", :static ] ],
      scan('import "a"; x = `from "y" ${await import("./b.js")} ${z ? `${import(/* c */ "./c.js")}` : "from"}`; import "d"')
  end

  private
    def scan(source)
      Importmap::ImportScanner.new(source).imports.map { |import| [ import.specifier, import.kind ] }
    end
end
