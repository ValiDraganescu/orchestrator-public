; Code navigation (⌘-click): what declares a name.
(function_declaration name: (simple_identifier) @name) @definition.function
(protocol_function_declaration name: (simple_identifier) @name) @definition.method
(class_declaration name: (type_identifier) @name) @definition.class
(protocol_declaration name: (type_identifier) @name) @definition.interface
(typealias_declaration name: (type_identifier) @name) @definition.type
(property_declaration name: (pattern (simple_identifier) @name)) @definition.property
(protocol_property_declaration name: (pattern (simple_identifier) @name)) @definition.property
(enum_entry name: (simple_identifier) @name) @definition.member
(parameter name: (simple_identifier) @name) @definition.parameter
(lambda_parameter name: (simple_identifier) @name) @definition.parameter
