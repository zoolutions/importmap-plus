# frozen_string_literal: true

require "importmap/javascript_lexer"

# Every module specifier a JavaScript file names, in source order, with whether
# the browser resolves it while linking the module or later at runtime. What an
# import map has to define, read back out of the files the map serves.
#
# Importmap::JavascriptLexer says what is code, and only code is searched for
# the keywords: a `from` that ends one string says nothing about the string
# after it, and an import statement spelled out inside a string, a template or
# a comment is text — `/** @typedef {import('./slide.js').Slide} */`, or prose
# like `// 'en' from 'en-US'`. The code in a template's `${…}` does run, so an
# import in there is reported.
#
# A specifier built at runtime isn't reported at all, which is the cautious
# direction for the one caller: a specifier missed leaves the app exactly as
# broken as it was before anyone ran the check.
class Importmap::ImportScanner
  Import = Struct.new(:specifier, :kind, keyword_init: true) # :nodoc:

  # `import("x")` of a string literal, then every static spelling: the bare
  # `import "x"` and the `from "x"` that ends `import a from "x"`,
  # `import {a} from "x"`, `import * as a from "x"`, `export {a} from "x"` and
  # `export * from "x"`. The lookbehind keeps `loader.import(` and identifiers
  # ending in `import` or `from` out. It is matched against
  # #code, where a string is its number in @strings.
  #
  # The closing `[),]` on the dynamic branch is what makes a computed
  # specifier — `import(name)`, `import("./" + name)` — match nothing
  # rather than match half of something.
  # Importmap::ModuleInspector::COMPUTED_IMPORT_REGEXP makes the same test from
  # the other side, on the source itself: a string with an escaped quote or a
  # line comment before it still reads as computed there, which only keeps a
  # package remote.
  IMPORT_REGEXP = /
    (?<![\w.$])
    (?:
      import\s*\(\s*"(\d+)"\s*[),] |
      (?:from|import)\s*"(\d+)"
    )
  /x.freeze # :nodoc:
  # What a string has to hold to name a module: something, no whitespace,
  # control character or backtick, no `${` interpolation, and at least one word
  # character. A file the lexer misread can still offer up prose.
  SPECIFIER_REGEXP = /\A(?!.*\$\{)[^\s`[:cntrl:]]*\w[^\s`[:cntrl:]]*\z/.freeze # :nodoc:

  # A dot and the space between it and the property it names, which the
  # lookbehind of IMPORT_REGEXP can't look past. Not the dot of a number, after
  # which a new statement can start.
  SPACED_DOT_REGEXP = /(?<![\w$])((?!\d)[\w$]*+)(?<!\.\.)\.\s+/.freeze # :nodoc:
  # Whether there is any such dot to look for: the search above stops at every
  # word, and hardly any file has one.
  SPACED_KEYWORD_REGEXP = /\.\s+(?:import|from)/.freeze # :nodoc:
  # A run of `\uXXXX` is taken at once: two can be the halves of one character.
  ESCAPE_REGEXP = /((?:\\u\h{4})+)|\\u\{(\h{1,6})\}|\\x(\h{2})|\\(\r\n|.)/m.freeze # :nodoc:

  attr_reader :source

  def initialize(source)
    @source = source.to_s
  end

  def imports
    @imports ||= code.scan(IMPORT_REGEXP).filter_map do |dynamic, static|
      specifier = unescape(@strings[(dynamic || static).to_i])
      next unless specifier.match?(SPECIFIER_REGEXP)

      Import.new(specifier: specifier, kind: dynamic ? :dynamic : :static)
    end
  end

  private
    # The source with each comment a space, each string its number in @strings,
    # and each regex literal and template a pair of backticks, a template's
    # followed by the code it interpolates.
    def code
      @strings = []
      code = +""
      Importmap::JavascriptLexer.new(source).tokens.each do |token|
        append(code, token)
        token.interpolated.each { |inner| append(code, inner) }
      end
      code.match?(SPACED_KEYWORD_REGEXP) ? code.gsub(SPACED_DOT_REGEXP, "\\1.") : code
    end

    def append(code, token)
      if token.kind == :code
        code << token.text
      elsif token.kind != :literal
        code << " "
      elsif token.text.start_with?('"', "'")
        code << %("#{@strings.size}")
        @strings << token.text[1..-2]
      else
        code << "``"
      end
    end

    # The string's value, which is what the browser resolves. A `\n` or its like
    # becomes a space: no specifier holds either.
    def unescape(string)
      return string unless string.include?("\\")

      string.gsub(ESCAPE_REGEXP) do
        if $1
          [ $1.delete("\\\\u") ].pack("H*").encode("UTF-8", "UTF-16BE", invalid: :replace, undef: :replace)
        elsif (code_point = $2 || $3)
          character = [ code_point.hex ].pack("U")
          character.valid_encoding? ? character : "\uFFFD"
        elsif $4.match?(/[\r\n]/)
          ""
        else
          $4.match?(/[bfnrtv0]/) ? " " : $4
        end
      end
    end
end
