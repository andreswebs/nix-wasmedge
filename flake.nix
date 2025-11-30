{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    wasmedge-src.url = "github:WasmEdge/WasmEdge/0.15.0";
    wasmedge-src.flake = false;
  };

  outputs = { self, nixpkgs, flake-utils, wasmedge-src }@args:
    let
      overlay = final: prev: {
        inherit (self.packages.${final.system} or {})
        wasmedge-core
        wasmedge-full
        wasi-nn-ggml
        wasi-nn-whisper
        wasi-nn-tflite
        wasi-nn-piper
        wasi-nn-bitnet
        wasi-nn-mlx;
        wasmedge = (self.packages.${final.system} or {}).default or null;
      };
    in
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        # Compute Darwin deployment target from optional output arg `darwinTarget` or pkgs.apple-sdk.version
        darwinTargetStr = if pkgs.stdenv.isDarwin then (
          if (args ? darwinTarget) && (args.darwinTarget != null) then args.darwinTarget else (
            let
              sdkVer = pkgs.apple-sdk.version or "15.0";
              parts = pkgs.lib.splitString "." sdkVer;
              major = pkgs.lib.elemAt parts 0;
              minor = pkgs.lib.optionalString (pkgs.lib.length parts > 1) (pkgs.lib.elemAt parts 1);
            in if minor == "" then "${major}.0" else "${major}.${minor}"
          )
        ) else null;
        llvmPackages = pkgs.llvmPackages_18;

        # Base build inputs (toolchain + core deps)
        baseBuildInputs = with pkgs; [
          cmake
          llvmPackages.clang-unwrapped
          llvmPackages.lld
          llvmPackages.llvm
          openssl
          libffi
          ncurses
          pkg-config
          libxml2
          spdlog
        ];

        # Extra deps required / useful for plugin builds (FetchContent plugins kept ON per Option A)
        pluginExtraInputs = with pkgs; [
          ffmpeg
          opencv
          zlib
          simdjson
          onnxruntime
          python3
        ];

        # Helper: common non-WASI-NN plugin flags (platform-neutral subset)
        commonPluginFlags = [
          "-DWASMEDGE_BUILD_PLUGINS=ON"
          "-DWASMEDGE_PLUGIN_WASI_CRYPTO=ON"
          # Disable WASI_HTTP to avoid network FetchContent (cpr) during Nix builds
          "-DWASMEDGE_PLUGIN_WASI_HTTP=OFF"
          # TODO: WASI_LOGGING kept implicit (not active until >=0.15.0)
          # Disable IMAGE plugin to avoid FetchContent of stb in Nix sandbox
          "-DWASMEDGE_PLUGIN_IMAGE=OFF"
          "-DWASMEDGE_PLUGIN_LLMC=OFF"
          "-DWASMEDGE_PLUGIN_OCR=OFF"
          "-DWASMEDGE_PLUGIN_OPENCVMINI=ON"
          "-DWASMEDGE_PLUGIN_STABLEDIFFUSION=OFF"
          "-DWASMEDGE_PLUGIN_TENSORFLOW=OFF"
          "-DWASMEDGE_PLUGIN_TENSORFLOWLITE=OFF"
          "-DWASMEDGE_PLUGIN_ZLIB=ON"
          "-DWASMEDGE_PLUGIN_FFMPEG=OFF"
        ];

        linuxOnlyPluginFlags = [
          "-DWASMEDGE_PLUGIN_PROCESS=ON"
          "-DWASMEDGE_PLUGIN_WASM_BPF=ON" # TODO: validate libbpf strategy, may need to disable if missing
          "-DWASMEDGE_PLUGIN_WASI_POLL=ON"
        ];

        macArm64Flags = [
          "-DWASMEDGE_PLUGIN_STABLEDIFFUSION_METAL=ON"
          "-DWASMEDGE_PLUGIN_WASI_NN_GGML_LLAMA_METAL=ON"
          "-DWASMEDGE_PLUGIN_WASI_NN_WHISPER_METAL=ON"
        ];

        # Version/Source selection: use input tag by default; allow override via outputs arg `wasmedgeVersion`.
        # Try to parse version from the upstream input URL if available (expects .../WasmEdge/<tag>).
        upstreamInputUrl = (self.inputs.wasmedge-src.url or null);
        parsedVersion = if upstreamInputUrl != null then (
          let parts = pkgs.lib.splitString "/" upstreamInputUrl;
              last = pkgs.lib.last parts;
              # Strip possible query params from URL-like strings
              ver = pkgs.lib.head (pkgs.lib.splitString "?" last);
          in ver
        ) else null;
        upstreamVersionOverride = if (args ? wasmedgeVersion) && (args.wasmedgeVersion != null) then args.wasmedgeVersion else null;
        upstreamVersion = if upstreamVersionOverride != null then upstreamVersionOverride else (
          if parsedVersion != null && pkgs.lib.hasPrefix "v" parsedVersion then pkgs.lib.removePrefix "v" parsedVersion
          else (if parsedVersion != null then parsedVersion else "0.15.0")
        );
        upstreamSrc = if upstreamVersionOverride != null then (
          pkgs.fetchFromGitHub {
            owner = "WasmEdge";
            repo = "WasmEdge";
            rev = upstreamVersion;
            # When overriding version, update the hash after first build error.
            hash = pkgs.lib.fakeHash;
          }
        ) else wasmedge-src;

        # Function to build WasmEdge with an optional WASI-NN backend (single backend per derivation)
        mkWasmEdge = { name, version ? upstreamVersion, backend ? null, extraFlags ? [], enablePlugins ? true }:
          pkgs.stdenv.mkDerivation {
            inherit name version;
            src = upstreamSrc;
            nativeBuildInputs = [ pkgs.git pkgs.ninja ];
            buildInputs = baseBuildInputs ++ pkgs.lib.optionals enablePlugins pluginExtraInputs;
            # Rely on nixpkgs toolchain defaults; no manual libc++/abi flags.
            NIX_CFLAGS_COMPILE = [ "-fno-lto" ];
            cmakeFlags = [
              "-DCMAKE_BUILD_TYPE=Debug"
              "-DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF"
              "-DCMAKE_POLICY_DEFAULT_CMP0065=NEW"
              "-DWASMEDGE_BUILD_TESTS=OFF"
              "-DWASMEDGE_BUILD_TOOLS=OFF"
              "-DBUILD_SHARED_LIBS=OFF"
              "-DWASMEDGE_USE_LLVM=ON"
              # Ensure we use nixpkgs LLVM / LLD
              "-DLLVM_DIR=${llvmPackages.llvm.dev}/lib/cmake/llvm"
              "-DLLD_DIR=${llvmPackages.lld.dev}/lib/cmake/lld"
              "-DCMAKE_C_COMPILER=${llvmPackages.clang}/bin/clang"
              "-DCMAKE_CXX_COMPILER=${llvmPackages.clang}/bin/clang++"
              # Use platform default linker on macOS to avoid C++ ABI issues
              # Help CMake find OpenSSL and FFI in Nix/macOS environments
              "-DOPENSSL_ROOT_DIR=${pkgs.openssl.dev}"
              "-DOPENSSL_INCLUDE_DIR=${pkgs.openssl.dev}/include"
              "-DOPENSSL_CRYPTO_LIBRARY=${pkgs.openssl.out}/lib/libcrypto.dylib"
            ]
            ++ pkgs.lib.optionals (system == "aarch64-darwin" && darwinTargetStr != null) [
              "-DCMAKE_OSX_DEPLOYMENT_TARGET=${darwinTargetStr}"
            ]
            ++ pkgs.lib.optionals enablePlugins commonPluginFlags
            ++ pkgs.lib.optionals (enablePlugins && pkgs.stdenv.isLinux) linuxOnlyPluginFlags
            ++ pkgs.lib.optionals (enablePlugins && system == "aarch64-darwin") macArm64Flags
            ++ pkgs.lib.optionals (backend != null) ["-DWASMEDGE_PLUGIN_WASI_NN_BACKEND=${backend}"]
            ++ extraFlags;
            # TODO: Consider adding -DWASMEDGE_LINK_LLVM_STATIC=OFF explicitly (default OFF) for clarity.
            # TODO: Heavy backends (OpenVINO, PyTorch, ChatTTS, CUDA variants) intentionally omitted for now.
          };

        # Core runtime (no plugins)
        wasmedge-core = mkWasmEdge { name = "wasmedge-core"; enablePlugins = false; extraFlags = [ "-DWASMEDGE_BUILD_PLUGINS=OFF" ]; };

        # Full plugin build (excluding WASI-NN backend specific selection)
        wasmedge-full = mkWasmEdge { name = "wasmedge-full"; enablePlugins = true; };

        # WASI-NN backend variants
        wasmedge-wasi-nn-ggml = mkWasmEdge { name = "wasmedge-wasi-nn-ggml"; backend = "GGML"; enablePlugins = true; };
        wasmedge-wasi-nn-whisper = mkWasmEdge { name = "wasmedge-wasi-nn-whisper"; backend = "Whisper"; enablePlugins = true; };
        wasmedge-wasi-nn-tflite = mkWasmEdge { name = "wasmedge-wasi-nn-tflite"; backend = "TensorFlowLite"; enablePlugins = true; };
        wasmedge-wasi-nn-piper = mkWasmEdge { name = "wasmedge-wasi-nn-piper"; backend = "Piper"; enablePlugins = true; };
        wasmedge-wasi-nn-bitnet = mkWasmEdge {
          name = "wasmedge-wasi-nn-bitnet";
          backend = "BitNet";
          enablePlugins = true;
          extraFlags = (
            if pkgs.stdenv.isLinux then
              pkgs.lib.optionals (system == "x86_64-linux") ["-DWASMEDGE_PLUGIN_WASI_NN_BITNET_X86_TL2=ON"] ++
              pkgs.lib.optionals (system == "aarch64-linux") ["-DWASMEDGE_PLUGIN_WASI_NN_BITNET_ARM_TL1=ON"]
            else pkgs.lib.optionals (system == "aarch64-darwin") ["-DWASMEDGE_PLUGIN_WASI_NN_BITNET_ARM_TL1=ON"]
          ); # TODO: verify BitNet support on macOS arm64
        };
        wasmedge-wasi-nn-mlx = mkWasmEdge {
          name = "wasmedge-wasi-nn-mlx";
          backend = "MLX";
          enablePlugins = true;
          extraFlags = pkgs.lib.optionals (system == "aarch64-darwin") ["-DCMAKE_POLICY_VERSION_MINIMUM=3.5"];
        };
        # TODO: Future backend derivations (disabled for now): openvino, openvino-genai, pytorch, chattts, cuda, blas.

        in {
          packages = {
            wasmedge-core = wasmedge-core;
            wasmedge-full = wasmedge-full;
            wasi-nn-ggml = wasmedge-wasi-nn-ggml;
            wasi-nn-whisper = wasmedge-wasi-nn-whisper;
            wasi-nn-tflite = wasmedge-wasi-nn-tflite;
            wasi-nn-piper = wasmedge-wasi-nn-piper;
            wasi-nn-bitnet = wasmedge-wasi-nn-bitnet;
            wasi-nn-mlx = wasmedge-wasi-nn-mlx;
            default = wasmedge-full;
          };

          devShells = {
            default = pkgs.mkShell {
              buildInputs = (with pkgs; [
                ffmpeg
                opencv
                ninja
                gcovr
              ]) ++ baseBuildInputs ++ pluginExtraInputs;
              LIBCLANG_PATH = "${llvmPackages.libclang.lib}/lib";
              CC = "clang";
              CXX = "clang++";
              LLVM_DIR = "${llvmPackages.llvm.dev}/lib/cmake/llvm";
              LLD_DIR = "${llvmPackages.lld.dev}/lib/cmake/lld";
              WASMEDGE_PLUGIN_PATH = "$PWD/build/plugins"; # Informational; adjust after build
            };
          };

        }
    ) // {
      overlays.default = overlay;
    };
}
