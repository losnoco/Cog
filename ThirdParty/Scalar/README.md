Scalar API Reference, the browser build that renders the Remote Control HTTP API's OpenAPI document
(`CogRemoteControl/openapi.yaml`) as an interactive reference. Cog serves it at `/v1/docs` while the HTTP API is on.

`standalone.js` is `dist/browser/standalone.js` from the npm package `@scalar/api-reference` 1.86.1, unmodified
(<https://registry.npmjs.org/@scalar/api-reference/-/api-reference-1.86.1.tgz>, integrity
`sha512-A+i2G1Pbybb+Cppx3Mo6cX9FK+OFVV4DLmNYizdtfDm++rR5PzGjuunzCZXvnH1GaCiLyXxPrDACoSdsPOITmQ==`; the file's
SHA-256 is `7c604ff1531d8111ddb2a8886bf980f81dedd9ab6d485b83d2c4d0198d9ce9ce`). It is self-contained: no chunks,
web fonts, `eval` or workers. Its source map isn't included; the last line still names it, so a browser's developer
tools ask for it and get a 404.

The page that loads it, `CogRemoteControl/Docs/`, turns off what would reach Scalar's servers (telemetry, the AI agent,
the MCP button, the request proxy), and Cog serves the page under a Content Security Policy that allows connections to
Cog only.

To update: download the package's tarball, check it against the integrity in the registry's metadata
(`https://registry.npmjs.org/@scalar/api-reference/<version>`), copy `dist/browser/standalone.js` and
`THIRD_PARTY_NOTICES` here, and update the version above and in `Acknowledgements/components.json`. Look at the
configuration options the new version adds (they're listed in the bundle, each with a `typeComment`) for anything
else that phones home.

Scalar is licensed under the MIT license (see `LICENSE`, from <https://github.com/scalar/scalar>); the code it bundles
carries the notices in `THIRD_PARTY_NOTICES`.
