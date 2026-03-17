#include "jsonschema.h"
#include <stdio.h>
#include <string.h>

int main(void) {
    const char *schema_json =
        "{\"type\": \"object\","
        " \"properties\": {"
        "   \"name\": {\"type\": \"string\", \"minLength\": 1},"
        "   \"age\": {\"type\": \"integer\", \"minimum\": 0},"
        "   \"email\": {\"type\": \"string\", \"format\": \"email\"}"
        " },"
        " \"required\": [\"name\", \"email\"]}";

    jsonschema_schema *schema = jsonschema_parse(schema_json, strlen(schema_json));
    if (!schema) {
        fprintf(stderr, "schema parse failed\n");
        return 1;
    }

    /* Valid input */
    const char *good = "{\"name\": \"Alice\", \"age\": 30, \"email\": \"alice@example.com\"}";
    jsonschema_result *r1 = jsonschema_validate(schema, good, strlen(good));
    printf("valid input: %s\n", jsonschema_result_is_valid(r1) ? "true" : "false");
    jsonschema_free_result(r1);

    /* Invalid input */
    const char *bad = "{\"age\": -5, \"email\": \"not-an-email\"}";
    jsonschema_result *r2 = jsonschema_validate(schema, bad, strlen(bad));
    printf("invalid input: %s\n", jsonschema_result_is_valid(r2) ? "true" : "false");

    size_t n = jsonschema_result_error_count(r2);
    for (size_t i = 0; i < n; i++) {
        size_t msg_len, path_len;
        const char *msg = jsonschema_result_error_message(r2, i, &msg_len);
        const char *path = jsonschema_result_error_path(r2, i, &path_len);
        printf("  %.*s: %.*s\n", (int)path_len, path, (int)msg_len, msg);
    }
    jsonschema_free_result(r2);

    jsonschema_free_schema(schema);
    return 0;
}
