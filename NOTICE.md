# Sources and records

The runtime is vendored from [Chat App Factory](https://github.com/smithersai/chat-app-factory/tree/aa7483a2f5357a3ffc686b501e2e2825120e1ace). It adapts the MIT-licensed [Guillotine Factory](https://github.com/evmts/guillotine-factory/tree/d65386a80f93f97f83a625001dbba233d48e215a) and [Apron Client Factory](https://github.com/smithersai/apron-client-factory/tree/fbc68ff6982ff6528c94a00768968df6a1513ea3). AgentFiles and GenerationEvidence come from [Smithers](https://github.com/smithersai/smithers/tree/8ad0d313f5a017ee075641e4447ab3b37b6032da), under [its license](library/LICENSE). The factory now imports AgentFiles and GenerationEvidence directly from the pinned @smthrs/agent package.

Field adapts this runtime and build scaffolding from [Smithers Factory](https://github.com/smithersai/smithers-factory/tree/8d5e25a268f78a97f54cba9dd9394501cd8bb3f5) under [its MIT license](factory/LICENSE).

The baseline imports the reviewed Field Zig modules and additional contract tests as interactive answers. It records file content and action inputs, without any provider attestation or inference of time or cost to write them. Verify records against a trusted revision. An adjacent checksum alone cannot authenticate changes.
