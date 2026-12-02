; Code navigation (⌘-click): what declares a name. `@name` is the declared
; identifier, `@definition.<kind>` the declaring node. Locals (inside a
; function) are scoped by `NavigationLanguage`, not here.
(function_declaration name: (identifier) @name) @definition.function
(generator_function_declaration name: (identifier) @name) @definition.function
(function_signature name: (identifier) @name) @definition.function
(class_declaration name: (_) @name) @definition.class
(abstract_class_declaration name: (type_identifier) @name) @definition.class
(interface_declaration name: (type_identifier) @name) @definition.interface
(type_alias_declaration name: (type_identifier) @name) @definition.type
(enum_declaration name: (identifier) @name) @definition.enum
(enum_body (property_identifier) @name) @definition.member
(enum_assignment name: (property_identifier) @name) @definition.member
(internal_module name: (identifier) @name) @definition.module
(module name: (identifier) @name) @definition.module
(method_definition name: (_) @name) @definition.method
(method_signature name: (_) @name) @definition.method
(abstract_method_signature name: (_) @name) @definition.method
(public_field_definition name: (_) @name) @definition.property
(property_signature name: (_) @name) @definition.property
(variable_declarator name: (identifier) @name) @definition.variable
(pair key: (property_identifier) @name) @definition.property
(required_parameter pattern: (identifier) @name) @definition.parameter
(optional_parameter pattern: (identifier) @name) @definition.parameter
(arrow_function parameter: (identifier) @name) @definition.parameter
(catch_clause parameter: (identifier) @name) @definition.variable
(object_pattern (shorthand_property_identifier_pattern) @name) @definition.variable
(array_pattern (identifier) @name) @definition.variable
(type_parameter name: (type_identifier) @name) @definition.parameter
