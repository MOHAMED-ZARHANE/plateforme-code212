#!/usr/bin/env bash
# Compare deux conteneurs du même digest sous le même nombre de requêtes.
# Le candidat reçoit DELAI_MS, les deux conteneurs répondent à /api/soumissions.
# Usage Jenkins : scripts/canary-comparer.sh sha256:<64 hex>
set -euo pipefail

DIGEST="${1:?usage: canary-comparer.sh sha256:<64 hex>}"
REGISTRE="${REGISTRE:-localhost:5000}"
PROJET="${PROJET:-code212-projets}"
DELAI="${DELAI_CANDIDATE_MS:-250}"
N="${CANARY_REQUETES:-12}"
REF="${REGISTRE%/}/${PROJET}@${DIGEST}"
DOSSIER="target/canary"
SUFFIXE="${BUILD_NUMBER:-local}-$$"
BASE="code212-canary-base-${SUFFIXE}"
CANDIDAT="code212-canary-candidate-${SUFFIXE}"

[[ "${DIGEST}" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "Digest invalide : ${DIGEST}" >&2; exit 2; }
[[ "${DELAI}" =~ ^[0-9]+$ ]] && (( DELAI > 0 )) || {
  echo "DELAI_CANDIDATE_MS doit être un entier positif (reçu : ${DELAI})" >&2
  exit 2
}
[[ "${N}" =~ ^[0-9]+$ ]] && (( N >= 5 )) || { echo "CANARY_REQUETES doit être >= 5" >&2; exit 2; }
mkdir -p "${DOSSIER}"
printf 'role,digest,delai_ms,requete,latence_ms\n' > "${DOSSIER}/comparaison.csv"
nettoyer() {
  docker rm -f "${BASE}" "${CANDIDAT}" >/dev/null 2>&1 || true
}
trap nettoyer EXIT

docker run --detach --name "${BASE}" --env DELAI_MS=0 --publish 127.0.0.1::8080 "${REF}" >/dev/null
docker run --detach --name "${CANDIDAT}" --env "DELAI_MS=${DELAI}" --publish 127.0.0.1::8080 "${REF}" >/dev/null
BASE_ID="$(docker inspect --format='{{.Image}}' "${BASE}")"
CANDIDATE_ID="$(docker inspect --format='{{.Image}}' "${CANDIDAT}")"
[[ -n "${BASE_ID}" && "${BASE_ID}" == "${CANDIDATE_ID}" ]] || {
  echo "Les deux conteneurs ne proviennent pas du même digest ${DIGEST}" >&2
  exit 1
}
PORT_BASE="$(docker port "${BASE}" 8080/tcp | sed -n 's/.*://p' | head -1)"
PORT_CANDIDAT="$(docker port "${CANDIDAT}" 8080/tcp | sed -n 's/.*://p' | head -1)"
[[ -n "${PORT_BASE}" && -n "${PORT_CANDIDAT}" ]] || { echo "Ports locaux introuvables" >&2; exit 1; }
URL_BASE="http://127.0.0.1:${PORT_BASE}/api/soumissions"
URL_CANDIDAT="http://127.0.0.1:${PORT_CANDIDAT}/api/soumissions"
for URL in "${URL_BASE}" "${URL_CANDIDAT}"; do
  for _ in $(seq 1 30); do
    if curl -fsS -m 2 "${URL}" >/dev/null; then break; fi
    sleep 1
  done
  curl -fsS -m 2 "${URL}" >/dev/null || { echo "Application indisponible : ${URL}" >&2; exit 1; }
done

mesurer() {
  local role="$1" url="$2" delai="$3" i temps
  local somme="0"
  for i in $(seq 1 "${N}"); do
    temps="$(curl -fsS -m 10 -o /dev/null -w '%{time_total}' "${url}")"
    local ms
    ms="$(awk -v t="${temps}" 'BEGIN { printf "%.3f", t * 1000 }')"
    printf '%s,%s,%s,%s,%s\n' "${role}" "${DIGEST}" "${delai}" "${i}" "${ms}" >> "${DOSSIER}/comparaison.csv"
    somme="$(awk -v a="${somme}" -v b="${ms}" 'BEGIN { printf "%.3f", a + b }')"
  done
  awk -v s="${somme}" -v n="${N}" 'BEGIN { printf "%.3f", s / n }'
}

MOY_BASE="$(mesurer base "${URL_BASE}" 0)"
MOY_CANDIDAT="$(mesurer candidate "${URL_CANDIDAT}" "${DELAI}")"
{
  echo "digest=${DIGEST}"
  echo "requêtes par conteneur=${N}"
  echo "délai candidate (ms)=${DELAI}"
  echo "latence moyenne stable (ms)=${MOY_BASE}"
  echo "latence moyenne candidate (ms)=${MOY_CANDIDAT}"
} | tee "${DOSSIER}/resume.txt"

awk -v stable="${MOY_BASE}" -v candidate="${MOY_CANDIDAT}" -v delay="${DELAI}" \
  'BEGIN { if (candidate < stable + delay * 0.5) exit 1 }' || {
  echo "La candidate ne montre pas le ralentissement attendu" >&2
  exit 1
}
echo "Comparaison OK : le candidat du même digest est ralenti de ${DELAI} ms" | tee -a "${DOSSIER}/resume.txt"
