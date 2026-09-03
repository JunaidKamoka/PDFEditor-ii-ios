/*
 * Compiles MuPDF's OpenSSL-backed PKCS#7 signer into the app with libcrypto
 * enabled. MuPDF ships pkcs7-openssl.c as a *helper* (not part of libmupdf.a),
 * gated behind HAVE_LIBCRYPTO; defining it here and including the source pulls
 * the real implementation (pkcs7_openssl_read_pfx / sign / verify) into the app.
 * libcrypto itself is linked via Vendor/OpenSSL.xcframework.
 */
#define HAVE_LIBCRYPTO
#include "../../mupdf/source/helpers/pkcs7/pkcs7-openssl.c"
