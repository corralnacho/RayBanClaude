# Stockfish 19 (light build)

`stockfish-19-lite-single.js` and `.wasm` are unmodified files from the npm package `stockfish` 19.0.2
(https://github.com/nmrugg/stockfish.js, a WebAssembly build of https://stockfishchess.org).
They are licensed under the GPL-3.0, see `COPYING.txt`; the source code is available at both links.

The channel server starts the engine as a separate program and talks to it over standard input and
output (UCI). The full npm package is 200 MB, this build is 2 MB – that is why it is stored here.
