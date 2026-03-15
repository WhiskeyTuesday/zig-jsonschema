// zig-jsonschema: JSON Schema Draft 2020-12 validator
// C API header

#ifndef JSONSCHEMA_H
#define JSONSCHEMA_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Opaque handles
typedef struct jsonschema_schema jsonschema_schema;
typedef struct jsonschema_result jsonschema_result;

// Parse a JSON Schema from a JSON string.
// Returns an opaque handle on success, NULL on parse failure or unsupported keyword.
// The caller must free the handle with jsonschema_free_schema().
jsonschema_schema *jsonschema_parse(const char *schema_json, size_t schema_len);

// Free a schema handle.
void jsonschema_free_schema(jsonschema_schema *schema);

// Validate a JSON string against a parsed schema.
// Returns a result handle. The caller must free it with jsonschema_free_result().
// Returns NULL if the data JSON cannot be parsed.
jsonschema_result *jsonschema_validate(jsonschema_schema *schema,
                                       const char *data_json, size_t data_len);

// Returns 1 if valid, 0 if invalid.
int jsonschema_result_is_valid(jsonschema_result *result);

// Returns the number of validation errors.
size_t jsonschema_result_error_count(jsonschema_result *result);

// Get a specific error's message.
// Sets *out_len to the message length. Returns NULL if index is out of bounds.
// The returned pointer is valid until jsonschema_free_result() is called.
const char *jsonschema_result_error_message(jsonschema_result *result,
                                            size_t index, size_t *out_len);

// Get a specific error's instance path (e.g. "/data/email").
// Sets *out_len to the path length. Returns NULL if index is out of bounds.
const char *jsonschema_result_error_path(jsonschema_result *result,
                                         size_t index, size_t *out_len);

// Free a result handle.
void jsonschema_free_result(jsonschema_result *result);

#ifdef __cplusplus
}
#endif

#endif // JSONSCHEMA_H
