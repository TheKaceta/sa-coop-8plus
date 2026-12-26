(
set -euo pipefail

AUDIT_DIR="$HOME/sacoop-audit"
WORK_REPO="$AUDIT_DIR/sa-coop-android-8plus"
CACHE_DIR="$AUDIT_DIR/cache"
BASE_APK="$CACHE_DIR/SA-COOP-Android-Launcher-0.3.6.1.apk"
KEY_JSON="$AUDIT_DIR/coop-8plus-key.json"
APKSIGNER="$AUDIT_DIR/toolchain-android/android-sdk/build-tools/34.0.0/apksigner"
DESKTOP_DIR="$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Área de trabalho")"
OUT_DIR="$DESKTOP_DIR/SA-COOP-ANDROID-8PLUS"
APK_OUT="$OUT_DIR/SA-COOP-Android-8PLUS.apk"
APK_URL="https://github.com/Karimov-Akbar/sa-coop-android/releases/download/v0.3.6.1/SA-COOP-Android-Launcher-0.3.6.1.apk"

[ -d "$WORK_REPO/build/release/bin" ] || { echo "Workspace $WORK_REPO nao encontrado."; exit 1; }
[ -f "$WORK_REPO/build/launcher/classes.dex" ] || { echo "Launcher build/launcher/classes.dex nao encontrado."; exit 1; }

echo "[1/4] Baixando APK Launcher oficial v0.3.6.1 (base slim 66 MB)..."
mkdir -p "$CACHE_DIR" "$OUT_DIR"
if [ ! -f "$BASE_APK" ] || [ "$(stat -c '%s' "$BASE_APK")" -ne 66322181 ]; then
  curl -fSL --retry 3 "$APK_URL" -o "$BASE_APK.part"
  mv "$BASE_APK.part" "$BASE_APK"
fi

echo "[2/4] Empacotando mod 8-15 jogadores + Launcher + libs ARM64 e assinando esquema v2..."
cd "$WORK_REPO"
python3 - "$BASE_APK" "$APK_OUT" "$KEY_JSON" <<'PYEOF'
import os
import re
import sys
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path("tools").resolve()))
import android_patch
import apk_sign

base_apk = Path(sys.argv[1])
out_apk = Path(sys.argv[2])
key_path = sys.argv[3]

launcher_dir = Path("build/launcher")
bin_dir = Path("build/release/bin")

new_dex = (launcher_dir / "classes.dex").read_bytes()
assert new_dex[:4] == b"dex\n", "build/launcher/classes.dex invalido"

replace_libs = {}
for so_name in ("libcoop.so", "libsacooplauncher.so", "libSACOOP_loader.so",
                "libGPS64.so", "libMoreSettings64.so", "libSAUtils64.so"):
    p = bin_dir / so_name
    assert p.is_file(), f"Biblioteca ausente: {p}"
    replace_libs[android_patch.LIB + so_name] = p.read_bytes()

launcher_assets_prefix = android_patch.LAUNCHER_ASSETS
new_assets = {
    launcher_assets_prefix + f.relative_to(launcher_dir / launcher_assets_prefix).as_posix(): f.read_bytes()
    for f in sorted((launcher_dir / launcher_assets_prefix).rglob("*")) if f.is_file()
}
assert new_assets, "Assets do launcher nao encontrados"

key = apk_sign.load_or_make_key(key_path)
src = zipfile.ZipFile(base_apk, "r")
names = {i.filename for i in src.infolist()}

for req in (android_patch.LIB + "libGame.so", android_patch.LIB + "libAML.so",
            android_patch.LIB + "libcoop.so", android_patch.LIB + "libsacooplauncher.so"):
    assert req in names, f"Entrada obrigatoria ausente no APK base: {req}"

launcher_dexes = [
    i.filename for i in src.infolist()
    if re.fullmatch(r"classes\d*\.dex", i.filename) and b"Lcom/sacoop/launcher/" in src.read(i)
]
assert len(launcher_dexes) == 1, f"Esperado 1 dex do launcher, encontrados: {launcher_dexes}"
launcher_dex_name = launcher_dexes[0]
print(f"  Launcher DEX detectado: {launcher_dex_name}")

part = Path(str(out_apk) + ".part")
out = android_patch.RawZip(part)
replaced = set()

with open(base_apk, "rb") as raw:
    for info in src.infolist():
        n = info.filename
        if n.startswith("META-INF/") and (n.endswith((".SF", ".RSA", ".DSA", ".EC")) or n == "META-INF/MANIFEST.MF"):
            continue
        if n.startswith(launcher_assets_prefix):
            continue
        if n == launcher_dex_name:
            out.add(n, new_dex)
            replaced.add(n)
        elif n in replace_libs:
            out.add(n, replace_libs[n])
            replaced.add(n)
        else:
            out.copy(raw, info)

for asset_name, asset_bytes in new_assets.items():
    out.add_stored(asset_name, asset_bytes)

assert launcher_dex_name in replaced
assert (android_patch.LIB + "libcoop.so") in replaced
assert (android_patch.LIB + "libsacooplauncher.so") in replaced

out.close(key)
os.replace(part, out_apk)
print(f"  Substituidos: {len(replaced)} arquivos ({launcher_dex_name} + libs) + {len(new_assets)} assets do launcher")
print(f"  APK gerado: {out_apk} ({out_apk.stat().st_size} bytes)")
PYEOF

echo "[3/4] Verificando assinatura APK v2 com apksigner..."
"$APKSIGNER" verify --print-certs "$APK_OUT"

echo "[4/4] Atualizando relatorio com dados do APK final..."
{
  echo ""
  echo "========================================================================"
  echo "APK FINAL EMPACOTADO (SA-COOP-Android-8PLUS.apk)"
  echo "========================================================================"
  echo "Data: $(date -Is)"
  echo "APK base: SA-COOP-Android-Launcher-0.3.6.1.apk"
  echo "Chave de assinatura propria (v2): $KEY_JSON"
  echo "Arquivo final: $APK_OUT"
  echo "Tamanho: $(stat -c '%s' "$APK_OUT") bytes"
  sha256sum "$APK_OUT"
  echo ""
  echo "Notas de instalacao:"
  echo "- Como o APK usa chave propria (para nao ser sobrescrito pelo auto-update oficial para 4P),"
  echo "  desinstale o APK oficial do SA:COOP antes de instalar este pela primeira vez."
  echo "- Ao abrir no celular, o Launcher baixa os dados do GTA SA automaticamente e ja entra"
  echo "  pronto para 2 a 15 jogadores (Protocolo 69, compativel com o PC SA-COOP-8PLUS)."
} >> "$OUT_DIR/RELATORIO_SA_COOP_ANDROID_8PLUS.txt"

echo "========================================================================"
echo "PRONTO! Instale no celular: $APK_OUT"
echo "========================================================================"
)
