#ifndef VELA_IPA_INSPECTOR_H
#define VELA_IPA_INSPECTOR_H
#include <stddef.h>
/* Reads only ZIP directory and main Info.plist, never extracts to the filesystem.
 * Caller frees *plist and *bundle_root using vela_free. ZIP64 is not supported. */
int vela_read_ipa(const char *path, unsigned char **plist, size_t *length,
                  char **bundle_root, char *error, size_t error_capacity);
int vela_has_entry(const char *path, const char *name);
void vela_free(void *value);
#endif

