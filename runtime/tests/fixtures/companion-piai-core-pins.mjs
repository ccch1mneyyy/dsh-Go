// Exact 1.12.0 SDK precondition after the complete core package patch, including
// the lazy reasoning helpers consumed by the 0.4 PiAI adapter.
// These are fixture identities. They neither activate core patches nor assert
// that later core commits or the complete core slice are compatible/ready.
export const piAiCoreSourcePins = Object.freeze({
  'dist/api/openai-completions.js': 'e5f5eed9fb231372aabffa6176d758d5359c65ddef6f80d707a6189ab781ad2b',
  'dist/api/openai-responses-shared.js': '223fb24b984124300b0a627b69744eb52224f264ce689ea401f0c2a499c48ad3',
  'dist/api/openai-responses.js': '0f892f48693c0c10f370066e9d5b7c77b7a5c76d2cdf12c7a47efb45f2aecd8f',
  'dist/api/anthropic-messages.js': 'af7e560f2e1db9a62aa9c62debe89cd92f3ceeadc4d0d9643f6b0bbe19885df9',
  'dist/api/anthropic-messages.lazy.js': '50d024dc5247e72009d2b2996020e4c20aa011145b9260583212b05b10e51f8c',
  'dist/utils/overflow.js': 'e9c94fcfcf1af6e6f782d1358f7bc2a673d9fb9f270b54b3c0a0d357177f4ed7',
});
