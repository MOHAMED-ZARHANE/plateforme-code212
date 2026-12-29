#!/usr/bin/env bash
# Barrière de recette : seul un digest déjà autorisé par l'encadrant passe.
# Usage Jenkins : approbation.sh attendre|exiger sha256:<64 hex> [revision]
# La révision reste optionnelle pour compatibilité avec l'appelant Jenkins ;
# l'API expose l'autorisation directement par digest.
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

# REVISION est volontairement facultative et non envoyée : la route autoritative
# GET /api/approbations/{digest} existe dans l'API actuelle.
: "${REVISION}"
CODE="$(curl -sS -m 10 -o /dev/null -w '%{http_code}' "${URL}" || true)"
if [[ "${CODE}" == 200 ]]; then
  echo "Digest autorisé par l'encadrant : ${DIGEST}"
  exit 0
fi
if [[ "${MODE}" == attendre ]]; then
  echo "Approbation en attente pour ${DIGEST} (HTTP ${CODE:-inconnu})"
  exit 1
fi
echo "RECETTE BLOQUÉE : le digest ${DIGEST} n'est pas autorisé (HTTP ${CODE:-inconnu})" >&2
exit 1
