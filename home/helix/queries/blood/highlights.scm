;;; Blood syntax highlighting queries for Helix
;;; Adapted from https://github.com/anomalyco/tree-sitter-blood
;;; (Helix resolves overlapping captures with last-match-wins precedence,
;;;  so general patterns appear before role-specific overrides.)

;;; Comments — `//` line comments and `///` doc comments
(line_comment) @comment.line
(shebang) @comment.line
(doc_comment) @comment.line.documentation

;;; Strings & characters
(string) @string
(raw_string) @string
(block_string) @string
(bytes_string) @string
(c_string) @string
(char) @constant.character
(escape_sequence) @constant.character.escape
(string_dollar) @constant.character.escape
(interpolation_name) @string.special

;;; Numbers & booleans
(number) @constant.numeric
(boolean) @constant.builtin.boolean

;;; Raw identifiers (`r#fn`, `r#requires`, `r#test`) — placed early so
;;; declarations, types, fields, and parameters override with their role.
(raw_identifier) @variable

;;; Visibility & keywords
(visibility) @keyword.storage.modifier

[
  "mut"
  "move"
  "view"
  "linear"
  "dyn"
  "extern"
  "default"
  "shareable"
] @keyword.storage.modifier

[
  "namespace"
  "struct"
  "enum"
  "const"
  "trait"
  "impl"
  "type"
  "service"
  "layer"
  "bundle"
  "let"
] @keyword.storage.type

"fn" @keyword.function

[
  "if"
  "else"
  "match"
] @keyword.control.conditional

[
  "loop"
  "while"
  "for"
  "continue"
  "break"
] @keyword.control.repeat

"return" @keyword.control.return

[
  "try"
  "catch"
  "fail"
  "fails"
  "assert"
] @keyword.control.exception

[
  "test"
  "prop"
  "requires"
  "ensures"
  "needs"
  "where"
  "is"
  "in"
  "from"
  "provide"
  "defer"
  "errdefer"
  "scope"
  "fork"
  "all"
  "race"
  "race_ok"
  "with_timeout"
] @keyword

(self) @variable.builtin
(self_type) @type.builtin

;;; Types
(type_path) @type
(type_parameter name: [(identifier) (raw_identifier)] @type.parameter)
(scalar_type) @type.builtin
((type_segment (identifier) @type.builtin)
  (#any-of? @type.builtin "simd" "buf"))

;;; Members, fields, parameters (before call/constructor overrides)
(member_expr property: [(identifier) (raw_identifier)] @variable.other.member)
(field name: [(identifier) (raw_identifier)] @variable.other.member)
(field_initializer name: [(identifier) (raw_identifier)] @variable.other.member)
(parameter name: [(identifier) (raw_identifier)] @variable.parameter)
(closure_parameter name: [(identifier) (raw_identifier)] @variable.parameter)
(block_params name: [(identifier) (raw_identifier)] @variable.parameter)

;;; Functions & method calls (override member_expr property)
(fn_item name: [(identifier) (raw_identifier)] @function)
(call_expr
  function: (primary (path (path_segment (identifier) @function))))
(call_expr
  function: (member_expr property: (identifier) @function.method))
(generic_call_expr
  function: (primary (path (path_segment (identifier) @function))))
(generic_call_expr
  function: (member_expr property: (identifier) @function.method))

;;; Constructors & enum variants (override member_expr/type_path)
(construct_expr
  (path (path_segment (identifier) @constructor)))
(construct_expr
  (member_expr property: (identifier) @constructor))
(implicit_variant) @constructor
(manifest_item ["Package" "Workspace"] @constructor)
(variant name: [(identifier) (raw_identifier)] @type.enum.variant)

;;; Attributes & pins
(attribute) @attribute
(pin) @attribute

;;; Quote holes & splices
(dollar_hole) @string.special.symbol
(quote_open) @keyword

;;; Operators
[
  "+"
  "-"
  "*"
  "/"
  "%"
  "&"
  "|"
  "^"
  "!"
  "~"
  ".."
  "..="
  "..."
  "->"
  "=>"
  "=="
  "!="
  "<="
  ">="
  "<<"
  ">>"
  "&&"
  "||"
  "??"
  "+="
  "-="
  "*="
  "/="
  "%="
  "&="
  "|="
  "^="
  "<<="
  ">>="
  "="
  "<"
  ">"
  "?"
] @operator

;;; Punctuation
["(" ")" "[" "]" "{" "}"] @punctuation.bracket
["," ";" ":" "::" "."] @punctuation.delimiter
