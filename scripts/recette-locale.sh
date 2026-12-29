#!/usr/bin/env bash
# Recette sans cluster : lance l'image du digest approuvé et contrôle identité + santé.
set -euo pipefail

DIGEST="${DIGEST_APPROUVE:?DIGEST_APPROUVE manquant}"
REGISTRE="${REGISTRE:-localhost:5000}"
PROJET="${PROJET:-code212-projets}"
IMAGE_REF="${REGISTRE%/}/${PROJET}@${DIGEST}"
DOSSIER="target/recette"
NOM="code212-recette-${BUILD_NUMBER:-local}-$$"
mkdir -p "${DOSSIER}"
printf '%s\n' "inconnu" > "${DOSSIER}/digest-observe.txt"
printf '%s\n' "ECHEC" > "${DOSSIER}/sante.txt"
nettoyer() { docker rm -f "${NOM}" >/dev/null 2>&1 || true; }
trap nettoyer EXIT

[[ "${DIGEST}" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "Digest invalide : ${DIGEST}" >&2; exit 2; }
docker run --detach --name "${NOM}" --publish 127.0.0.1::8080 "${IMAGE_REF}" >/dev/null
IMAGE_ID="$(docker image inspect --format='{{.Id}}' "${IMAGE_REF}")"
CONTAINER_IMAGE_ID="$(docker inspect --format='{{.Image}}' "${NOM}")"
[[ -n "${IMAGE_ID}" && "${IMAGE_ID}" == "${CONTAINER_IMAGE_ID}" ]] || {
  echo "L'image du conteneur ne correspond pas à ${IMAGE_REF}" >&2
  exit 1
}
printf '%s\n' "${DIGEST}" > "${DOSSIER}/digest-observe.txt"

PORT="$(docker port "${NOM}" 8080/tcp | sed -n 's/.*://p' | head -1)"
[[ -n "${PORT}" ]] || { echo "Port local du conteneur introuvable" >&2; exit 1; }
URL="http://127.0.0.1:${PORT}/health"
for _ in $(seq 1 30); do
  if curl -fsS -m 2 "${URL}" >/dev/null; then
    printf '%s\n' "OK" > "${DOSSIER}/sante.txt"
    echo "Recette OK : ${IMAGE_REF} répond sainement sur /health"
    exit 0
  fi
  sleep 1
done
echo "Recette en échec : /health ne répond pas pour ${IMAGE_REF}" >&2
docker logs "${NOM}" > "${DOSSIER}/conteneur.log" 2>&1 || true
exit 1
