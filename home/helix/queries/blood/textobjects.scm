(fn_item
  body: (_) @function.inside) @function.around

[
  (struct_item)
  (enum_item)
  (trait_item)
  (impl_item)
  (service_item)
] @class.around

(parameter) @parameter.inside

[
  (line_comment)
  (doc_comment)
] @comment.inside

[
  (line_comment)+
  (doc_comment)+
] @comment.around
