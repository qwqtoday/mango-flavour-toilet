# Open-IOV module signing certificate

This directory holds the **public** X.509 certificate used to sign
`vgsp.ko`. The matching private key must never be committed here.

Generate a key pair with:

```bash
./scripts/open-iov-signing-key.sh "$HOME/.config/open-iov/signing"
```

The certificate is DER-encoded so it can be passed directly to `mokutil`.
Then commit `certs/open-iov-module-signing.der` and add the generated
`open-iov-module-signing.key` as the GitHub Actions secret
`OPEN_IOV_MODULE_SIGNING_KEY`.
