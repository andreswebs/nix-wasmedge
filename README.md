# nix-wasmedge

Nix flake for WasmEdge.

## Usage

### Using as an Overlay

The flake provides a default overlay that can be layered over nixpkgs:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    wasmedge.url = "github:andreswebs/nix-wasmedge";
  };

  outputs = { self, nixpkgs, wasmedge }:
    let
      system = "x86_64-linux"; # or your target system
      pkgs = import nixpkgs {
        inherit system;
        overlays = [ wasmedge.overlays.default ];
      };
    in {
      # Now you can use WasmEdge packages directly from pkgs
      packages.${system}.my-app = pkgs.stdenv.mkDerivation {
        # ...
        buildInputs = [ pkgs.wasmedge ];
      };
    };
}
```

### Available Packages

The overlay provides the following packages:

- `wasmedge` (alias for `wasmedge-core`) - Core WasmEdge runtime without plugins
- `wasmedge-core` - Core WasmEdge runtime without plugins
- `wasmedge-full` - Full WasmEdge with all compatible plugins
- `wasi-nn-ggml` - WasmEdge with WASI-NN GGML backend
- `wasi-nn-whisper` - WasmEdge with WASI-NN Whisper backend
- `wasi-nn-tflite` - WasmEdge with WASI-NN TensorFlow Lite backend
- `wasi-nn-piper` - WasmEdge with WASI-NN Piper backend
- `wasi-nn-bitnet` - WasmEdge with WASI-NN BitNet backend
- `wasi-nn-mlx` - WasmEdge with WASI-NN MLX backend (macOS only)

### Direct Package Usage

You can also use packages directly without the overlay:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-wasmedge.url = "github:andreswebs/nix-wasmedge";
  };

  outputs = { self, nixpkgs, nix-wasmedge }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
    in {
      packages.${system}.my-app = pkgs.stdenv.mkDerivation {
        # ...
        buildInputs = [ nix-wasmedge.packages.${system}.wasmedge-core ];
      };
    };
}
```

## Authors

**Andre Silva** - [@andreswebs](https://github.com/andreswebs)

## License

This project is licensed under the [Unlicense](UNLICENSE).
