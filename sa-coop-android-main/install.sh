(
set -euo pipefail

AUDIT_DIR="$HOME/sacoop-audit"
ORIG_REPO="$AUDIT_DIR/sa-coop-android-main"
WORK_REPO="$AUDIT_DIR/sa-coop-android-8plus"
TC_DIR="$AUDIT_DIR/toolchain-android"
NDK_DIR="$TC_DIR/android-ndk-r27d"
SDK_DIR="$TC_DIR/android-sdk"
DESKTOP_DIR="$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Área de trabalho")"
OUT_DIR="$DESKTOP_DIR/SA-COOP-ANDROID-8PLUS"
REPORT="$OUT_DIR/RELATORIO_SA_COOP_ANDROID_8PLUS.txt"
export PYTHONUTF8=1

echo "[1/7] Verificando dependencias (python3, git, curl, unzip, zip, JDK 17)..."
MISSING=()
for pkg_cmd in "python3:python3" "git:git" "curl:curl" "unzip:unzip" "zip:zip"; do
  cmd="${pkg_cmd%%:*}"
  pkg="${pkg_cmd##*:}"
  command -v "$cmd" >/dev/null 2>&1 || MISSING+=("$pkg")
done
if ! command -v javac >/dev/null 2>&1; then
  MISSING+=("java-17-openjdk-devel")
fi
if [ ${#MISSING[@]} -gt 0 ]; then
  echo "Instalando pacotes ausentes via dnf: ${MISSING[*]}"
  sudo dnf install -y "${MISSING[@]}"
fi
export JAVA_HOME="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
echo "  JAVA_HOME=$JAVA_HOME"

echo "[2/7] Preparando copia separada de trabalho (preservando o repositorio original SHA-256)..."
if [ ! -d "$ORIG_REPO/.git" ]; then
  mkdir -p "$AUDIT_DIR"
  git clone https://github.com/Karimov-Akbar/sa-coop-android.git "$ORIG_REPO"
fi
rm -rf "$WORK_REPO"
cp -a "$ORIG_REPO" "$WORK_REPO"
git -C "$WORK_REPO" reset --hard >/dev/null
git -C "$WORK_REPO" clean -fdx >/dev/null
cd "$WORK_REPO"

echo "[3/7] Baixando Android NDK r27d e Android SDK (android-34 + build-tools 34.0.0)..."
mkdir -p "$TC_DIR"
if [ ! -x "$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin/clang++" ]; then
  curl -fSL --retry 3 "https://dl.google.com/android/repository/android-ndk-r27d-linux.zip" -o "$TC_DIR/ndk-r27d.zip"
  rm -rf "$NDK_DIR"
  unzip -q "$TC_DIR/ndk-r27d.zip" -d "$TC_DIR"
  rm -f "$TC_DIR/ndk-r27d.zip"
fi
if [ ! -f "$SDK_DIR/platforms/android-34/android.jar" ] || [ ! -d "$SDK_DIR/build-tools/34.0.0" ]; then
  if [ ! -x "$SDK_DIR/cmdline-tools/latest/bin/sdkmanager" ]; then
    curl -fSL --retry 3 "https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip" -o "$TC_DIR/cmdtools.zip"
    mkdir -p "$SDK_DIR/cmdline-tools"
    rm -rf "$SDK_DIR/cmdline-tools/latest" "$SDK_DIR/cmdline-tools/cmdline-tools"
    unzip -q "$TC_DIR/cmdtools.zip" -d "$SDK_DIR/cmdline-tools"
    mv "$SDK_DIR/cmdline-tools/cmdline-tools" "$SDK_DIR/cmdline-tools/latest"
    rm -f "$TC_DIR/cmdtools.zip"
  fi
  yes | "$SDK_DIR/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$SDK_DIR" --licenses >/dev/null 2>&1 || true
  "$SDK_DIR/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$SDK_DIR" "platforms;android-34" "build-tools;34.0.0"
fi
export ANDROID_NDK="$NDK_DIR"
export ANDROID_SDK="$SDK_DIR"

echo "[4/7] Aplicando patches Linux + 8-15 jogadores + Protocolo 69 (sincronizado com PC)..."
python3 - <<'PYEOF'
import re
from pathlib import Path

def patch_file(rel: str, replacements: list[tuple[str, str]]):
    p = Path(rel)
    text = p.read_text(encoding="utf-8")
    for old, new in replacements:
        assert old in text, f"Trecho esperado nao encontrado em {rel}:\n{old}"
        assert text.count(old) == 1, f"Trecho ambiguo em {rel}:\n{old}"
        text = text.replace(old, new, 1)
    p.write_text(text, encoding="utf-8")
    print(f"  patched: {rel}")

def ensure_include(rel: str, header: str):
    p = Path(rel)
    text = p.read_text(encoding="utf-8")
    inc = f'#include "{header}"'
    if inc not in text:
        text = re.sub(r'^(#include\b)', inc + '\n\\1', text, count=1, flags=re.M)
        p.write_text(text, encoding="utf-8")
        print(f"  included {header} in: {rel}")

# 1. tools/build.py: suporte nativo a NDK linux-x86_64
patch_file("tools/build.py", [
    (
        'BIN = NDK / "toolchains" / "llvm" / "prebuilt" / "windows-x86_64" / "bin"\n'
        'CC, CXX, STRIP = BIN / "clang.exe", BIN / "clang++.exe", BIN / "llvm-strip.exe"',
        'PREBUILT = "windows-x86_64" if os.name == "nt" else "linux-x86_64"\n'
        'EXE_SUFFIX = ".exe" if os.name == "nt" else ""\n'
        'BIN = NDK / "toolchains" / "llvm" / "prebuilt" / PREBUILT / "bin"\n'
        'CC, CXX, STRIP = BIN / f"clang{EXE_SUFFIX}", BIN / f"clang++{EXE_SUFFIX}", BIN / f"llvm-strip{EXE_SUFFIX}"'
    ),
])

# 2. Protocolo e Versao (identicos ao SA-COOP-8PLUS de PC: 15 jogadores, protocolo 69)
patch_file("src/common/api/protocol/Protocol.h", [
    (
        "constexpr int kMaxPlayers = 4;  // the host chooses 2 to 4 creating the game (the copies take turns in CWorld::Players[1])",
        "constexpr int kMaxPlayers = 15;  // 4-bit owner field in net ids allows 1..15 (ids 0..14); copies take turns in CWorld::Players[1]"
    ),
])
patch_file("src/common/config/version/Version.h", [
    (
        "constexpr uint32_t kProtocolVersion = 68;  // 68: the key exchange and the sealing of the game (api/net/Kex.h)",
        "constexpr uint32_t kProtocolVersion = 69;  // 69: 8-15 player build (synchronized with PC SA-COOP-8PLUS)"
    ),
])

# 3. Lobby C++: aceitar partidas publicas com ate proto::kMaxPlayers jogadores
ensure_include("src/common/api/lobby/Lobby.cpp", "common/api/protocol/Protocol.h")
patch_file("src/common/api/lobby/Lobby.cpp", [
    (
        "    if (g.max < 2 || g.max > 4 || g.players < 1 || g.players > g.max) return false;",
        "    if (g.max < 2 || g.max > proto::kMaxPlayers || g.players < 1 || g.players > g.max) return false;"
    ),
])

# 4. Garages Android: remover static_assert(kMaxPlayers == 4) e inicializar array com DOOR_NONE
patch_file("src/android/features/garages/Garages.cpp", [
    (
        "    uint8_t their[proto::kMaxPlayers] = {DOOR_NONE, DOOR_NONE, DOOR_NONE, DOOR_NONE};",
        "    uint8_t their[proto::kMaxPlayers];\n"
        "    Door() { std::fill(std::begin(their), std::end(their), (uint8_t)DOOR_NONE); }"
    ),
    (
        "static_assert(proto::kMaxPlayers == 4, \"their's initialiser names each player\");\n",
        ""
    ),
])

# 5. ConnectMenu & Config Android: remover travas 3 / 4
ensure_include("src/android/pages/connect-menu/ConnectMenu.cpp", "common/api/protocol/Protocol.h")
patch_file("src/android/pages/connect-menu/ConnectMenu.cpp", [
    (
        "                Cfg().maxPlayers = 2 + (Cfg().maxPlayers - 2 + d + 3) % 3;",
        "                {\n"
        "                    int n = coop::proto::kMaxPlayers - 1;\n"
        "                    Cfg().maxPlayers = 2 + (Cfg().maxPlayers - 2 + d + n) % n;\n"
        "                }"
    ),
])

ensure_include("src/android/shared/config/Config.cpp", "common/api/protocol/Protocol.h")
patch_file("src/android/shared/config/Config.cpp", [
    (
        "    if (maxPlayers < 2 || maxPlayers > 4) maxPlayers = 2;",
        "    if (maxPlayers < 2 || maxPlayers > coop::proto::kMaxPlayers) maxPlayers = 2;"
    ),
])
patch_file("src/android/shared/config/Config.h", [
    (
        "    int maxPlayers = 2;     // the phone hosts: how many play, 2 to 4",
        "    int maxPlayers = 2;     // the phone hosts: how many play, 2 to 15"
    ),
])

# 6. HostScenes & Minigames Android: escalonar posicoes para rank >= 3 (5-15 jogadores)
patch_file("src/android/features/host-scenes/HostScenes.cpp", [
    (
        "            float h = it->second.front().heading, side = rank == 1 ? 0.9f : -0.9f;",
        "            float h = it->second.front().heading, side = ((rank & 1) ? 1.0f : -1.0f) * 0.9f * (float)((rank + 1) / 2);"
    ),
])
patch_file("src/android/features/minigames/Minigames.cpp", [
    (
        "    return rank == 1 ? 3.14159265f : rank >= 2 ? -1.5707963f : 0.0f;",
        "    if (rank < 3) return rank == 1 ? 3.14159265f : rank == 2 ? -1.5707963f : 0.0f;\n"
        "    return 1.5707963f + (float)((rank - 3) % 6) * 1.04719755f;"
    ),
])

# 7. Launcher Java Android: liberar 2 a 15 jogadores no HostPage e no Lobby
patch_file("src/android-launcher/java/com/sacoop/launcher/HostPage.java", [
    (
        '        int players = Math.max(2, Math.min(4, ini.getInt("server", "max_players", 2)));',
        '        int players = Math.max(2, Math.min(15, ini.getInt("server", "max_players", 2)));'
    ),
    (
        '            set("server", "max_players", String.valueOf(players == 4 ? 2 : players + 1));',
        '            set("server", "max_players", String.valueOf(players >= 15 ? 2 : players + 1));'
    ),
])
patch_file("src/android-launcher/java/com/sacoop/launcher/Lobby.java", [
    (
        "        if (g.max < 2 || g.max > 4 || g.players < 1 || g.players > g.max) return null;",
        "        if (g.max < 2 || g.max > 15 || g.players < 1 || g.players > g.max) return null;"
    ),
])
PYEOF

echo "[5/7] Executando validacoes estaticas (FSD e i18n)..."
FSD_OUT=$(python3 tools/fsd_check.py)
echo "$FSD_OUT"
I18N_OUT=$(python3 tools/i18n_check.py && echo "i18n check: ok")
echo "$I18N_OUT"

echo "[6/7] Compilando bibliotecas nativas ARM64 (NDK r27d) e Launcher Java/DEX..."
python3 tools/build.py
python3 tools/build_launcher.py

echo "[7/7] Exportando binarios Android, guia de instalacao e relatorio TXT para $OUT_DIR..."
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/bin" "$OUT_DIR/launcher"
cp -a build/release/bin/. "$OUT_DIR/bin/"
cp -a build/launcher/. "$OUT_DIR/launcher/"
(cd "$OUT_DIR" && zip -qr "SA-COOP-ANDROID-8PLUS.zip" bin launcher)

cat > "$OUT_DIR/COMO_INSTALAR_ANDROID.txt" <<'EOF'
COMO USAR O SA:COOP ANDROID 8-15 JOGADORES (PROTOCOLO 69 - COMPATIVEIS COM PC SA-COOP-8PLUS)
=========================================================================================

1. MOD DIRETO (SE VOCE JA TEM O APK OFICIAL DO SA:COOP ANDROID INSTALADO NO CELULAR):
   - Copie o arquivo `bin/libcoop.so` para a pasta de mods da AML no aparelho:
     Android/data/com.rockstargames.gtasa/mods/libcoop.so
     (Voce pode abrir essa pasta diretamente pelo botao de pasta de mods no Launcher oficial).
   - Abra o jogo e use o menu dentro do jogo (ConnectMenu / Criar servidor) para escolher
     de 2 a 15 jogadores ou entrar em um servidor PC/Android compilado com Protocolo 69.
   - Nota: no Launcher Java oficial sem repacotamento, a tela inicial ainda exibira 2..4,
     mas o menu interno do mod (`libcoop.so`) ja opera com 2..15 jogadores e protocolo 69.

2. GERANDO UM APK COMPLETO DO ZERO (SE VOCE TIVER SEU PROPRIO APK DO GTA SA 2.11.311):
   - O workspace compilado ficou em ~/sacoop-audit/sa-coop-android-8plus.
   - Use `tools/android_patch.py` apontando para seu `game.apk` (2.11.311), `libAML.so`,
     `--mod build/release/bin/libcoop.so`, `--launcher build/launcher` (que ja traz
     o HostPage/Lobby de 2..15 jogadores), `--ports build/release/bin` e os packs do PC
     (`~/sacoop-audit/sa-coop-8plus/package/coop/skinpacks` e `packs`).
EOF

{
  echo "========================================================================"
  echo "RELATORIO TECNICO - SA:COOP ANDROID 8+ JOGADORES (PROTOCOLO 69)"
  echo "========================================================================"
  echo "Data: $(date -Is)"
  echo "Commit base: $(git log -1 --oneline)"
  echo "Limite configurado (proto::kMaxPlayers): 15 jogadores (IDs 0..14)"
  echo "Protocolo: 69 (sincronizado com PC SA-COOP-8PLUS)"
  echo "Destino: $OUT_DIR"
  echo ""
  echo "1. ARQUIVOS MODIFICADOS"
  echo "-----------------------"
  git status --short
  echo ""
  echo "2. ALTERACOES REALIZADAS"
  echo "------------------------"
  echo "- src/common/api/protocol/Protocol.h: kMaxPlayers elevado de 4 para 15."
  echo "- src/common/config/version/Version.h: kProtocolVersion elevado de 68 para 69 (compativel com PC 8+)."
  echo "- src/common/api/lobby/Lobby.cpp: filtro de lista publica g.max elevado para proto::kMaxPlayers."
  echo "- src/android/features/garages/Garages.cpp: removido static_assert(kMaxPlayers == 4) e inicializado array their[] com DOOR_NONE."
  echo "- src/android/pages/connect-menu/ConnectMenu.cpp: seletor de jogadores atualizado de % 3 para proto::kMaxPlayers - 1."
  echo "- src/android/shared/config/Config.cpp e Config.h: clamp de maxPlayers elevado de 4 para proto::kMaxPlayers."
  echo "- src/android/features/host-scenes/HostScenes.cpp: WayFor() escalonado para rank >= 3."
  echo "- src/android/features/minigames/Minigames.cpp: SideAngle() distribuido para rank >= 3."
  echo "- src/android-launcher/java/com/sacoop/launcher/HostPage.java e Lobby.java: limites elevados de 4 para 15."
  echo "- tools/build.py: suporte nativo a Android NDK linux-x86_64 no Linux."
  echo ""
  echo "3. AMBIENTE E TOOLCHAIN"
  echo "-----------------------"
  grep -E "^(NAME|VERSION)=" /etc/os-release || true
  echo "NDK: android-ndk-r27d (27.3.13750724, linux-x86_64, aarch64-linux-android28)"
  echo "SDK: android-34 + build-tools 34.0.0"
  echo "JDK: $JAVA_HOME"
  echo "Python: $(python3 --version)"
  echo ""
  echo "4. RESULTADOS DE VALIDACAO E COMPILACAO"
  echo "---------------------------------------"
  echo "$FSD_OUT"
  echo "$I18N_OUT"
  echo "python3 tools/build.py (6 libs ARM64 .so): SUCESSO"
  echo "python3 tools/build_launcher.py (classes.dex + libsacooplauncher.so + assets): SUCESSO"
  echo ""
  echo "5. SHA-256 DOS BINARIOS ANDROID GERADOS"
  echo "---------------------------------------"
  (cd "$OUT_DIR" && sha256sum bin/*.so launcher/classes.dex launcher/libsacooplauncher.so SA-COOP-ANDROID-8PLUS.zip)
  echo ""
  echo "6. LIMITACOES CONHECIDAS"
  echo "------------------------"
  echo "- O APK base do GTA SA 2.11.311 e os binarios proprietarios/draft (ci-inputs: libAML.so, SkyGFX, JPatch, pc-textures) nao sao distribuidos no repo; use libcoop.so em mods/ sobre o SA:COOP Android existente ou gere o APK com seu game.apk via tools/android_patch.py."
  echo "- Teto de protocolo fixado em 15 jogadores (codificacao 4 bits em Vehicles.cpp, Peds.cpp e Fire.cpp)."
  echo "- Incompativel com versoes oficiais 0.3.6.1 (protocolo 68): PC e Android devem rodar ambos a compilacao Protocolo 69."
  echo "- Veiculos, barcos (Aboard.cpp clamp 0..2) e cutscenes POSE_CAR mantem os limites fisicos originais."
  echo "- Validacao em runtime real com 8+ celulares/PCs conectados em rede e recomendada antes de publicar."
  echo ""
  echo "7. DIFF COMPLETO"
  echo "----------------"
  git diff
} > "$REPORT"

echo "========================================================================"
echo "CONCLUIDO! Binarios Android e relatorio em: $OUT_DIR"
echo "Relatorio: $REPORT"
echo "========================================================================"
)
