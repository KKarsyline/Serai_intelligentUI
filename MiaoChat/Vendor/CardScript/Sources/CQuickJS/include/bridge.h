#ifndef CARD_SCRIPT_BRIDGE_H
#define CARD_SCRIPT_BRIDGE_H
#include <stddef.h>
char *cs_evaluate(const char *source, const char *state, const char *action, const char *context, size_t *out_len, char **error);
void cs_free(void *ptr);
#endif
