; Code navigation (⌘-click): what declares a name.
(function_declaration name: (identifier) @name) @definition.function
(method_declaration name: (field_identifier) @name) @definition.method
(type_spec name: (type_identifier) @name) @definition.type
(const_spec name: (identifier) @name) @definition.constant
(var_spec name: (identifier) @name) @definition.variable
(field_declaration name: (field_identifier) @name) @definition.property
(short_var_declaration left: (expression_list (identifier) @name)) @definition.variable
(parameter_declaration name: (identifier) @name) @definition.parameter
(range_clause left: (expression_list (identifier) @name)) @definition.variable
