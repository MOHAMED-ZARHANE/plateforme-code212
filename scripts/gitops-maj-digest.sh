#!/usr/bin/env bash
# Remplace le digest de recette versionné dans Git et archive le patch pour Jenkins.
# Usage : scripts/gitops-maj-digest.sh sha256:<64 hex>
set -euo pipefail

DIGEST="${1:?usage: gitops-maj-digest.sh sha256:<64 hex>}"
FICHIER="deploy/recette/kustomization.yaml"
SORTIE="target/gitops/recette.patch"

[[ "${DIGEST}" =~ ^sha256:[0-9a-f]{64}$ ]] || {
  echo "Digest invalide : sha256:<64 caractères hexadécimaux> attendu" >&2
  exit 2
}
[[ -f "${FICHIER}" ]] || { echo "Fichier absent : ${FICHIER}" >&2; exit 1; }
[[ "$(grep -Ec '^[[:space:]]*digest:[[:space:]]*sha256:[0-9a-f]{64}[[:space:]]*$' "${FICHIER}")" == 1 ]] || {
  echo "Le fichier doit contenir exactement un digest SHA-256" >&2
  exit 1
}

TMP="$(mktemp)"
trap 'rm -f "${TMP}"' EXIT
sed -E "s/^([[:space:]]*digest:[[:space:]]*).*/\1${DIGEST}/" "${FICHIER}" > "${TMP}"
cat "${TMP}" > "${FICHIER}"
mkdir -p "$(dirname "${SORTIE}")"
git diff --no-ext-diff -- "${FICHIER}" > "${SORTIE}"
git diff --check -- "${FICHIER}"
echo "Digest de recette déclaré : ${DIGEST}"
echo "Patch archivé : ${SORTIE}"
