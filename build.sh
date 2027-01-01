#!/usr/bin/env bash
set -o errexit

mix deps.get --only prod
MIX_ENV=prod mix compile

# Prefetch the Tailwind and esbuild binaries with curl. The mix packages download
# them via Erlang :httpc, which fails TLS verification on Render's OTP 28.0.2
# (bad_cert, max_path_length_reached). Placing the binaries at the paths the
# packages expect makes them skip their own download.
TAILWIND_VERSION="4.3.3"
ESBUILD_VERSION="0.25.4"
mkdir -p _build

if [ ! -x "_build/tailwind-linux-x64-${TAILWIND_VERSION}" ]; then
  curl -fsSL "https://github.com/tailwindlabs/tailwindcss/releases/download/v${TAILWIND_VERSION}/tailwindcss-linux-x64" \
    -o "_build/tailwind-linux-x64-${TAILWIND_VERSION}"
  chmod +x "_build/tailwind-linux-x64-${TAILWIND_VERSION}"
fi

if [ ! -x "_build/esbuild-linux-x64" ]; then
  ESBUILD_TMP="$(mktemp -d)"
  curl -fsSL "https://registry.npmjs.org/@esbuild/linux-x64/-/linux-x64-${ESBUILD_VERSION}.tgz" \
    -o "${ESBUILD_TMP}/esbuild.tgz"
  tar -xzf "${ESBUILD_TMP}/esbuild.tgz" -C "${ESBUILD_TMP}" package/bin/esbuild
  mv "${ESBUILD_TMP}/package/bin/esbuild" "_build/esbuild-linux-x64"
  chmod +x "_build/esbuild-linux-x64"
  rm -rf "${ESBUILD_TMP}"
fi

MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix phx.gen.release
MIX_ENV=prod mix release --overwrite
