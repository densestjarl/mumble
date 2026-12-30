// SPDX-License-Identifier: BSD-3-Clause

#ifndef NOBLE_CHAT_FILE_CRYPTO_H
#define NOBLE_CHAT_FILE_CRYPTO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// The Swift target supplies fixed-size, checked buffers. Keep the C
// library headers private to this target and check their ABI at build time.
enum {
	NC_SIGN_PUBLIC = 1952,
	NC_SIGN_SECRET = 4032,
	NC_SIGNATURE   = 3309,
	NC_KEM_PUBLIC  = 1184,
	NC_KEM_SECRET  = 2400,
	NC_KEM_CIPHER  = 1088,
	NC_KEM_SHARED  = 32
};

bool nc_sign_keys(void *pk, void *sk);
bool nc_sign(void *signature, const void *hash, const void *context, size_t context_length, const void *sk);
bool nc_verify(const void *signature, const void *hash, const void *context, size_t context_length, const void *pk);
bool nc_kem_keys(void *pk, void *sk);
bool nc_encapsulate(void *cipher, void *shared, const void *pk);
bool nc_decapsulate(void *shared, const void *cipher, const void *sk);
bool nc_argon2id(void *key, const void *password, size_t length, const void *salt, uint32_t memory_kib, uint32_t time,
				 uint32_t lanes);
void nc_erase(void *bytes, size_t count);

#endif
