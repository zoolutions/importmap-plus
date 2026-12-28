# frozen_string_literal: true

require "test_helper"
require "timeout"
require "importmap/javascript_lexer"

class Importmap::JavascriptLexerTest < ActiveSupport::TestCase
  test "a slash after a value divides" do
    assert_literals [], "a/b/c"
    assert_literals [], "f(a)/b/c"
    assert_literals [], "(a+b)/2/c"
    assert_literals [], "a[0]/b/c"
    assert_literals [], "1/2/3"
    assert_literals [], "i++/2/c"
    assert_literals [ '"a"' ], '"a"/b/c'
    assert_literals [ "`a`" ], "`a`/b/c"
    assert_literals [ "/a/g" ], "x=/a/g/b/c"
  end

  test "a slash after an operator, a keyword or a block opens a regex literal" do
    assert_literals [ "/a/g" ], "x=/a/g"
    assert_literals [ "/a/" ], "f(/a/)"
    assert_literals [ "/a/" ], "x=>/a/.test(x)"
    assert_literals [ "/a/" ], "return/a/.test(x)"
    assert_literals [ "/a/" ], "[.../a/.exec(x)]"
    assert_literals [ "/a/" ], "function f(){}/a/.test(x)"
    assert_literals [ "/a/" ], "/a/.test(x)"
    assert_literals [ "/a/" ], "export default/a/"
    assert_literals [], "a.default/b/c"
    assert_literals [ "/[/*`]/" ], "x=/[/*`]/"
  end

  test "a slash after the condition of a statement opens a regex literal" do
    assert_literals [ "/a/" ], "if(x)/a/.test(y)"
    assert_literals [ "/a/" ], "while (f(x)) /a/.test(y)"
    assert_literals [ "/a/" ], "for(const a of(b))/a/.test(y)"
    assert_literals [ "/[/*]/" ], "for await(const a of b)/[/*]/.test(y)"
    assert_literals [], "await(a)/b/c"
  end

  test "a property named like a keyword is a value" do
    assert_literals [], "a.return/b/c"
    assert_literals [], "a.if(x)/b/c"
    assert_literals [], "$in/b/c"
  end

  test "a slash after an object literal divides, and after a block does not" do
    assert_literals [], "x={a:1}/b/c"
    assert_literals [], "f({a:{b:1}}/b/c)"
    assert_literals [], "()=>{return{a:1}/b/c}"
    assert_literals [], "x={a:{b:{c:1}/b/c}}"
    assert_literals [ "/a/" ], "x={a(){b:{c()}/a/.test(x)}}"
    assert_literals [ "/a/" ], "switch(x){case 1:{y()}/a/.test(x)}"
    assert_literals [ "/a/" ], "if(x){y={}}/a/.test(x)"
    assert_literals [ "/a/" ], "x=()=>{}\n/a/.test(x)"
    assert_literals [ "/a/" ], "}/a/.test(x)"
    assert_literals [ "`${{a:1}/b}`" ], "x=`${{a:1}/b}`/c/d"
  end

  test "a slash after a variable named of divides, and after the of of a loop does not" do
    assert_literals [], "y=of/b/c"
    assert_literals [], "return of/b/c"
    assert_literals [], "if(x)of/b/c"
    assert_literals [ "/a/" ], "for(const x of/a/.exec(y))z"
    assert_literals [ "/a/" ], "for(const[x]of/a/.exec(y))z"
    assert_literals [ "/a/" ], "for(const{x}of/a/.exec(y))z"
  end

  test "a comment does not change what a slash means" do
    assert_literals [], "f(a)/* c *//b/c"
    assert_literals [ "/a/" ], "x=/* c *//a/"
  end

  test "a template is one literal, whatever it holds" do
    [
      "`a${b}c`",
      "`a${b?`c`:`d`}e`",
      "`${{a:{b:1}}.a}`",
      "`${f(\"}`\")}`",
      "`${a.replace(/[`}]/g,'')}`",
      "`${(a)/2+`${b/2}`}`",
      "`${a/* ` } */}`",
      "`${()=>{if(`${b}`)/[`}]/.test(c)}}`",
      "`${f(`${b}`)/2+`}`}`",
      "`\\`\\${`",
      "`$ $$ {}`"
    ].each { |template| assert_literals [ template ], "x=#{template};y/z/w" }
  end

  test "a template that never closes does not take the rest of the file with it" do
    assert_literals [ "`a${`", "'c'" ], "x=`a${`;y='c'"
    assert_literals [ "'c'" ], "x=`a;y='c'"
  end

  test "code between two literals or comments is one token" do
    assert_equal [ [ :code, "a = b(" ], [ :literal, "'c'" ], [ :code, ") / d; " ], [ :line_comment, "// e" ] ],
      kinds_and_texts(tokens("a = b('c') / d; // e"))
  end

  test "a template carries the tokens of its interpolations, nested ones included" do
    template = tokens("`a${b('c') /* d */ + `e${f}g`}h${/i/}`").first

    assert_equal [
      [ :code, "${b(" ], [ :literal, "'c'" ], [ :code, ") " ], [ :block_comment, "/* d */" ],
      [ :code, " + ${f}}${" ], [ :literal, "/i/" ], [ :code, "}" ]
    ], kinds_and_texts(template.interpolated)
  end

  test "a literal without interpolations carries none" do
    [ "'a'", "/a/", "`a`" ].each { |literal| assert_empty tokens(literal).first.interpolated }
    assert_empty tokens("`a${`").first.interpolated, "a template that never closes"
  end

  test "a string continued on the next line is one literal, whatever ends the line" do
    assert_literals [ "'a\\\nb'" ], "x='a\\\nb'"
    assert_literals [ "'a\\\r\nb'", '"c\\' + "\r\n" + 'd"' ], "x='a\\\r\nb'+\"c\\\r\nd\""
  end

  test "an apostrophe in a line comment opens no string" do
    assert_literals [ "'a'" ], "// don't\nx='a'"
  end

  test "nothing of the source is lost" do
    [ "", "a", "`", "/", "'", "/*", "`${", "é/ü/'ñ'", "x=`${`${", "\\", ")/a/" ].each do |source|
      assert_equal source, tokens(source).map(&:text).join
    end
  end

  test "templates nested thousands deep are read without overflowing the stack" do
    template = "`${" * 20_000 + "a" + "}`" * 20_000

    assert_literals [ template ], template
  end

  test "a string or regex literal that never closes does not hide the next one" do
    assert_literals [ '"c"' ], %(x="a\\"b\ny="c")
    assert_literals [ "/c/" ], %(x=/a[b\ny=/c/)
    assert_literals [ '"b"', "'c'" ], %(x=`${"b";y='c'), "read again without nested templates"
  end

  # The files come from a CDN. Retrying at every opener would make each of
  # these take minutes; read once, they take a fraction of a second.
  test "openers that never close are not searched for again" do
    size = 50_000

    [ "`" + "\\`" * size, '"' + '\\"' * size, "'" + "\\'" * size, "=/[" * size, "=/\\/" * size, "/* " * size,
      "`${" + '"' + '\\"' * size, "`${" + "/* " * size, "`${" + "=/[" * size ].each do |source|
      assert_equal source.length, Timeout.timeout(5) { tokens(source).sum { |token| token.text.length } }
    end
  end

  private
    def tokens(source)
      Importmap::JavascriptLexer.new(source).tokens
    end

    def kinds_and_texts(tokens)
      tokens.map { |token| [ token.kind, token.text ] }
    end

    def assert_literals(expected, source, message = source)
      assert_equal expected, tokens(source).select { |token| token.kind == :literal }.map(&:text), message
    end
end
