// SPDX-License-Identifier: BSD-3-Clause

#include "CFileCrypto.h"
#if !__has_include(<oqs/oqs.h>) || !__has_include(<argon2.h>)
#	error "Run Scripts/prepare-file-crypto.sh from mobile/ios first."
#endif
#include <argon2.h>
#include <oqs/oqs.h>

_Static_assert(NC_SIGN_PUBLIC == OQS_SIG_ml_dsa_65_length_public_key, "ML-DSA public key size");
_Static_assert(NC_SIGN_SECRET == OQS_SIG_ml_dsa_65_length_secret_key, "ML-DSA private key size");
_Static_assert(NC_SIGNATURE == OQS_SIG_ml_dsa_65_length_signature, "ML-DSA signature size");
_Static_assert(NC_KEM_PUBLIC == OQS_KEM_ml_kem_768_length_public_key, "ML-KEM public key size");
_Static_assert(NC_KEM_SECRET == OQS_KEM_ml_kem_768_length_secret_key, "ML-KEM private key size");
_Static_assert(NC_KEM_CIPHER == OQS_KEM_ml_kem_768_length_ciphertext, "ML-KEM ciphertext size");
_Static_assert(NC_KEM_SHARED == OQS_KEM_ml_kem_768_length_shared_secret, "ML-KEM shared key size");

bool nc_sign_keys(void *pk, void *sk) {
	return OQS_SIG_ml_dsa_65_keypair(pk, sk) == OQS_SUCCESS;
}

bool nc_sign(void *signature, const void *hash, const void *context, size_t context_length, const void *sk) {
	size_t written = 0;
	return OQS_SIG_ml_dsa_65_sign_with_ctx_str(signature, &written, hash, 48, context, context_length, sk)
			   == OQS_SUCCESS
		   && written == NC_SIGNATURE;
}

bool nc_verify(const void *signature, const void *hash, const void *context, size_t context_length, const void *pk) {
	return OQS_SIG_ml_dsa_65_verify_with_ctx_str(hash, 48, signature, NC_SIGNATURE, context, context_length, pk)
		   == OQS_SUCCESS;
}

bool nc_kem_keys(void *pk, void *sk) {
	return OQS_KEM_ml_kem_768_keypair(pk, sk) == OQS_SUCCESS;
}

bool nc_encapsulate(void *cipher, void *shared, const void *pk) {
	return OQS_KEM_ml_kem_768_encaps(cipher, shared, pk) == OQS_SUCCESS;
}

bool nc_decapsulate(void *shared, const void *cipher, const void *sk) {
	return OQS_KEM_ml_kem_768_decaps(shared, cipher, sk) == OQS_SUCCESS;
}

bool nc_argon2id(void *key, const void *password, size_t length, const void *salt, uint32_t memory_kib, uint32_t time,
				 uint32_t lanes) {
	return argon2id_hash_raw(time, memory_kib, lanes, password, length, salt, 32, key, 32) == ARGON2_OK;
}

void nc_erase(void *bytes, size_t count) {
	if (bytes && count)
		OQS_MEM_cleanse(bytes, count);
}
