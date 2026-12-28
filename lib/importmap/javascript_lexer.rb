# frozen_string_literal: true

require "strscan"

# Splits JavaScript into comments, literals and the code between them, for
# Importmap::ModuleInspector and Importmap::ImportScanner. It is no parser: it
# knows only enough to say where a literal ends, because one literal read wrong
# puts every quote after it out of step, and the rest of the file is then read
# inside out.
#
# Two things need more than a regexp. A `/` opens a regex literal or divides
# depending on what came before it, and before a `)` or a `}` that means what
# came before its opener: `if (x) /re/` against `f(x) / 2`, `if (x) {} /re/`
# against `y = {} / 2`. And a template literal
# holds code that can hold further templates.
class Importmap::JavascriptLexer
  NO_TOKENS = [].freeze # :nodoc:
  # +interpolated+ holds the Tokens of the code in a template literal's `${…}`,
  # the braces and any template nested in it included, without the text between.
  Token = Struct.new(:kind, :text, :interpolated) do # :nodoc:
    def initialize(kind, text, interpolated = NO_TOKENS)
      super
    end
  end

  BLOCK_COMMENT_REGEXP = %r{/\*.*?\*/}m.freeze # :nodoc:
  LINE_COMMENT_REGEXP = %r{//[^\n]*}.freeze # :nodoc:
  STRING_REGEXPS = {
    '"' => /"(?:[^"\\\n]|\\(?:\r\n|.))*+"/m,
    "'" => /'(?:[^'\\\n]|\\(?:\r\n|.))*+'/m
  }.freeze # :nodoc:
  # The body allows an escape or a character class, since both can hold the
  # delimiter.
  REGEXP_LITERAL_REGEXP = %r{/(?![*/])(?:[^/\\\n\[]|\\.|\[(?:[^\]\\\n]|\\.)*+\])++/[dgimsuvy]*}.freeze # :nodoc:
  # A template read without its nested templates: the fallback for a file with
  # one that never closes.
  FLAT_TEMPLATE_REGEXP = /`(?:[^`\\]|\\.)*+`/m.freeze # :nodoc:
  # How far a string or a regex literal that doesn't close can have been read.
  REST_OF_LINE_REGEXP = /(?:[^\\\n]|\\(?:\r\n|.))*+/m.freeze # :nodoc:
  TEMPLATE_TEXT_REGEXP = /(?:[^`\\$]|\\.|\$(?!\{))+/m.freeze # :nodoc:
  SPACE_REGEXP = /\s+/.freeze # :nodoc:
  # Whole words, so a keyword is never found at the end of an identifier, and
  # `++`, `--` and `...`, which mean something else than their last character.
  CODE_REGEXP = /[\p{Word}$]+|\+\+|--|\.\.\.|./m.freeze # :nodoc:

  # What a regex literal can follow.
  BEFORE_REGEXP = (%w[ ( , = : \[ ! & | ? { } ; + - * % ~ ^ < > ... ] +
    %w[ return throw typeof case in of do else yield await delete void instanceof new default ]).to_h { |token| [ token, true ] }.freeze # :nodoc:
  # What makes the `{` after it an object literal, which is then divided. After
  # anything else it is taken for a block, a function or a class, but for a `:`
  # in an object literal: elsewhere that can be a label's or a case's.
  BEFORE_OBJECT = BEFORE_REGEXP.except("{", "}", ";", ":", ">", "do", "else").freeze # :nodoc:
  # The keywords whose parentheses end in a statement, not in a value.
  BEFORE_CONDITION = %w[ if while for with ].freeze # :nodoc:

  def initialize(source)
    @scanner = StringScanner.new(source)
    @previous = nil
    @before_previous = nil
    @parentheses = []
    @braces = []
    @regexp_next = true
    @nested_templates = true
    @unclosed = {}
  end

  # Every character of the source, in order, as Tokens of kind :block_comment,
  # :line_comment, :literal or :code. Code that nothing interrupts is one Token,
  # not one for each word and operator of it.
  def tokens
    tokens = []

    until @scanner.eos?
      append(tokens, next_token)
    end

    tokens
  end

  private
    def append(tokens, token)
      if token.kind == :code && tokens.last&.kind == :code
        tokens.last.text << token.text
      else
        tokens << token
      end
    end

    def next_token
      if (text = @scanner.scan(SPACE_REGEXP))
        Token.new(:code, text)
      elsif (text = scan_block_comment)
        Token.new(:block_comment, text)
      elsif (text = @scanner.scan(LINE_COMMENT_REGEXP))
        Token.new(:line_comment, text)
      elsif (token = scan_literal)
        follow(token.text, regexp_next: false)
        token
      else
        # A copy: #append appends to it, and what it was is still @previous.
        Token.new(:code, scan_code.dup)
      end
    end

    def scan_literal
      return scan_template if @scanner.match?(/`/)

      text = scan_string_or_regexp
      Token.new(:literal, text) if text
    end

    def scan_string_or_regexp
      opener = @scanner.peek(1)

      if (string = STRING_REGEXPS[opener])
        scan_closed(opener, string) { @scanner.match?(REST_OF_LINE_REGEXP) }
      elsif opener == "/" && @regexp_next
        scan_closed(opener, REGEXP_LITERAL_REGEXP) { @scanner.match?(REST_OF_LINE_REGEXP) }
      end
    end

    def scan_block_comment
      scan_closed("/*", BLOCK_COMMENT_REGEXP) { @scanner.rest_size } if @scanner.match?(%r{/\*})
    end

    def scan_flat_template
      text = scan_closed("`", FLAT_TEMPLATE_REGEXP) { @scanner.rest_size }
      Token.new(:literal, text) if text
    end

    # An opener that never closes is stepped over, and so is every other of its
    # kind in the stretch that was searched (the block's value, in bytes):
    # searching again from each would be quadratic.
    def scan_closed(opener, regexp)
      start = @scanner.pos
      return if @unclosed[opener]&.cover?(start)

      @scanner.scan(regexp) || begin
        @unclosed[opener] = start...(start + yield)
        nil
      end
    end

    def scan_code
      text = @scanner.scan(CODE_REGEXP)

      case text
      when "("
        @parentheses.push(condition_next?)
        follow(text, regexp_next: true)
      when ")"
        follow(text, regexp_next: @parentheses.pop || false)
      when "{"
        @braces.push(!object_next?)
        follow(text, regexp_next: true)
      when "}"
        follow(text, regexp_next: @braces.empty? || @braces.pop)
      when "of"
        follow(text, regexp_next: loop_of?)
      else
        follow(text, regexp_next: @previous != "." && BEFORE_REGEXP.key?(text))
      end

      text
    end

    # Whether the parenthesis about to open holds the condition of a statement:
    # `if (`, but not `a.if(`; `for await (`, but not `await (`.
    def condition_next?
      return @before_previous == "for" if @previous == "await"

      @before_previous != "." && BEFORE_CONDITION.include?(@previous)
    end

    # Whether the `{` about to open is an object literal's. @braces holds what
    # #follow is told at the `}` of each open one: false for an object.
    def object_next?
      return @braces.last == false if @previous == ":"

      @before_previous != "." && BEFORE_OBJECT.key?(@previous)
    end

    # Whether the `of` just read is the one of `for (const x of y)`, which
    # follows what the loop declares, rather than a variable of that name.
    def loop_of?
      case @previous
      when "]", "}" then true
      when /\A[\p{Word}$]+\z/ then @before_previous == "." || !BEFORE_REGEXP.key?(@previous)
      else false
      end
    end

    def follow(text, regexp_next:)
      @before_previous = @previous
      @previous = text
      @regexp_next = regexp_next
    end

    # A template is one literal whatever its `${…}` hold. When one never
    # closes, the file is read as if templates couldn't nest: from here on
    # nothing better is known, and trying again at every backtick would be
    # quadratic.
    def scan_template
      return scan_flat_template unless @nested_templates

      start = @scanner.pos
      state = [ @previous, @before_previous, @parentheses, @braces, @regexp_next ]
      interpolated = scan_interpolations
      stop = @scanner.pos
      @previous, @before_previous, @parentheses, @braces, @regexp_next = state
      @scanner.pos = start

      if interpolated
        text = @scanner.string.byteslice(start, stop - start)
        @scanner.pos = stop
        Token.new(:literal, text, interpolated)
      else
        @nested_templates = false
        scan_flat_template
      end
    end

    # Walks to the backtick that closes the template and returns the Tokens of
    # the code on the way, or nil when it never closes. The depth of what is
    # open is kept on a stack rather than recursing, so a file can't nest its
    # way to a SystemStackError. A number is the braces open in a `${…}`.
    def scan_interpolations
      tokens = []
      @scanner.getch
      @parentheses = []
      @braces = []
      open = [ :template ]

      until open.empty?
        return if @scanner.eos?

        if open.last == :template
          @scanner.skip(TEMPLATE_TEXT_REGEXP)
          if (text = @scanner.scan(/\$\{/))
            open.push(0)
            @braces.push(true)
            append(tokens, Token.new(:code, text))
            follow("{", regexp_next: true)
          elsif @scanner.skip(/`/)
            open.pop
            follow("`", regexp_next: false)
          else
            return
          end
        elsif @scanner.skip(/`/)
          open.push(:template)
        else
          token = next_token
          append(tokens, token)
          next unless token.kind == :code

          case token.text
          when "{" then open[-1] += 1
          when "}" then open.last.zero? ? open.pop : open[-1] -= 1
          end
        end
      end

      tokens
    end
end
