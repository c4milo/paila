# The test-only TLS identity

`tools/stall_server.zig` serves under this identity with `--tls`, and `tools/run_check.sh` runs
the tool against it. No system trusts it, and nothing else may hold it: its private key is public.

- `identity.chain.pem`: the leaf's certificate for `localhost` and 127.0.0.1, then the CA's.
- `identity.key.pem`: the leaf's P-256 key, as PKCS #8.
- `identity.bundle.pem`: the CA's certificate alone, which a run names with `--cacert`.
- `identity.pin`: the SHA-256 of the leaf's SubjectPublicKeyInfo in hex, which a run names with
  `--pin`.

Both certificates are valid from 2026-01-01T00:00:00Z to 2126-01-01T00:00:00Z.

colibri's tool minted it on 2026-12-02, with the profile that colibri's chain check accepts:

```sh
go run tools/h2_interop/tls_identity.go <paila>/tools/testdata/tls/identity    # in colibri's tree
openssl x509 -inform DER -in identity.ca.der -out identity.bundle.pem
openssl x509 -inform DER -in identity.leaf.der -pubkey -noout \
  | openssl pkey -pubin -outform DER | sha256sum | cut -d' ' -f1 >identity.pin
```

The tool's other files (`.ca.der`, `.leaf.der`, `.priv`, `.pub`, `.name` and `.spki`) are not
kept.
