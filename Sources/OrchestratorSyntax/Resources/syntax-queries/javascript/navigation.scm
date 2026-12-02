; Code navigation (⌘-click): what declares a name. `@name` is the declared
; identifier, `@definition.<kind>` the declaring node. Locals (inside a
; function) are scoped by `NavigationLanguage`, not here.
(function_declaration name: (identifier) @name) @definition.function
(generator_function_declaration name: (identifier) @name) @definition.function
(class_declaration name: (_) @name) @definition.class
(method_definition name: (_) @name) @definition.method
(field_definition property: (_) @name) @definition.property
(variable_declarator name: (identifier) @name) @definition.variable
(pair key: (property_identifier) @name) @definition.property
(formal_parameters (identifier) @name) @definition.parameter
(formal_parameters (assignment_pattern left: (identifier) @name)) @definition.parameter
(arrow_function parameter: (identifier) @name) @definition.parameter
(catch_clause parameter: (identifier) @name) @definition.variable
(object_pattern (shorthand_property_identifier_pattern) @name) @definition.variable
(array_pattern (identifier) @name) @definition.variable
