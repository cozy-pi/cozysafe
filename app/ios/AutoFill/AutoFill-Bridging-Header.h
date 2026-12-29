// The extension's C functions in app/rust/src/ext_ffi.rs (see there for what each does).
// Every char* returned is freed with cs_ext_free, which wipes it.
#include <stddef.h>
#include <stdint.h>

char *cs_ext_open(const char *library_dir, const uint8_t *key, size_t len);
char *cs_ext_logins(void);
char *cs_ext_login(const char *id);
char *cs_ext_passkey_create(const char *login_id, const char *name, const char *rp,
                            const char *user, const char *handle);
char *cs_ext_passkey_assert(const char *item_id, const char *credential_id, const char *rp,
                            const uint8_t *hash, size_t len);
char *cs_ext_code(const char *id);
char *cs_ext_save_password(const char *login_id, const char *name, const char *user,
                           const char *password, const char *host);
void cs_ext_lock(void);
void cs_ext_free(char *s);
