#!/usr/bin/env bash
# Barrière de recette : seul un digest déjà autorisé par l'encadrant passe.
# Usage Jenkins : approbation.sh attendre|exiger sha256:<64 hex> [revision]
# Avec [revision], le digest doit être autorisé pour cette révision précisément : l'image d'une
# version ne peut pas partir en recette au nom d'une autre.
set -euo pipefail

MODE="${1:?usage: approbation.sh attendre|exiger sha256:<64 hex> [revision]}"
DIGEST="${2:?digest manquant}"
REVISION="${3:-}"
BASE="${PLATEFORME_URL:-http://host.docker.internal:8090}"
URL="${BASE%/}/api/approbations/${DIGEST}"

[[ "${DIGEST}" =~ ^sha256:[0-9a-f]{64}$ ]] || {
  echo "Digest invalide : sha256:<64 caractères hexadécimaux> attendu" >&2
  exit 2
}
case "${MODE}" in
  attendre|exiger) ;;
  *) echo "Mode inconnu : ${MODE} (attendre|exiger)" >&2; exit 2 ;;
esac

REPONSE="$(curl -sS -m 10 -w '\n%{http_code}' "${URL}" 2>/dev/null || true)"
CODE="$(echo "${REPONSE}" | tail -1)"
CORPS="$(echo "${REPONSE}" | head -n -1)"
if [[ "${CODE}" == 200 ]]; then
  AUTORISEE="$(echo "${CORPS}" | sed -n 's/.*"revision":"\([^"]*\)".*/\1/p')"
  if [[ -n "${REVISION}" && "${AUTORISEE}" != "${REVISION}" ]]; then
    echo "RECETTE BLOQUÉE : le digest ${DIGEST} est autorisé pour la révision ${AUTORISEE}, pas pour ${REVISION}" >&2
    exit 1
  fi
  echo "Digest autorisé par l'encadrant : ${DIGEST}"
  exit 0
fi
if [[ "${MODE}" == attendre ]]; then
  echo "Approbation en attente pour ${DIGEST} (HTTP ${CODE:-inconnu})"
  exit 1
fi
echo "RECETTE BLOQUÉE : le digest ${DIGEST} n'est pas autorisé (HTTP ${CODE:-inconnu})" >&2
exit 1
