#!/usr/bin/env python3
"""Turns the standalone MellorCraft HTML into MellorCraft/Web/index.html.

    python3 Tools/port_web.py path/to/mellorcraft.html

Every hook must match exactly once; if a newer game version changed one of these lines the
script stops and names it instead of producing a half-connected build.
"""
import pathlib, re, sys

OUT = pathlib.Path(__file__).resolve().parent.parent / "MellorCraft" / "Web" / "index.html"

# (original, replacement, expected number of matches)
HOOKS = [
    ("const mobileCpuCores = Math.max(1, Number(navigator.hardwareConcurrency) || 4);",
     "const mobileCpuCores = MellorNative.cores(Math.max(1, Number(navigator.hardwareConcurrency) || 4));", 1),
    ("const mobileDefaultDistance = isIOSDevice ? 2 : 4;", "const mobileDefaultDistance = MellorNative.renderDistance(isIOSDevice ? 2 : 4);", 1),
    ("const MOBILE_DEFAULT_RENDER_DISTANCE = LOW_END_MOBILE ? 2 : (isIOSDevice ? 2 : 4);",
     "const MOBILE_DEFAULT_RENDER_DISTANCE = MellorNative.renderDistance(LOW_END_MOBILE ? 2 : (isIOSDevice ? 2 : 4));", 1),
    # generation
    ("function initChunkGenerationWorker() {", "function initChunkGenerationWorker() {\nMellorNative.startWorld();", 1),
    ("const poolSize=LOW_POWER_DEVICE?1:", "const poolSize=MellorNative.enabled?MellorNative.workerCount:LOW_POWER_DEVICE?1:", 1),
    ("const worker = new Worker(url);", "const worker = MellorNative.enabled ? MellorNative.createWorker() : new Worker(url);", 1),
    ("applySharedEditsToChunk(generateChunk(", "applySharedEditsToChunk(MellorNative.generateNow(", 5),
    # meshing
    ("if (chunkMeshes.has(key) || chunkBuildSet.has(key)) return;", "if (chunkMeshes.has(key) || chunkBuildSet.has(key) || MellorNative.meshing(key)) return;", 1),
    ("if (chunkMeshes.has(key) || chunkBuildSet.has(key) || chunkGenerationPending.has(key)) return;",
     "if (chunkMeshes.has(key) || chunkBuildSet.has(key) || chunkGenerationPending.has(key) || MellorNative.meshing(key)) return;", 1),
    ("if(chunkMeshes.has(key)||chunkBuildSet.has(key)||chunkGenerationPending.has(key)||chunkGenerationQueued.has(key))continue;",
     "if(chunkMeshes.has(key)||chunkBuildSet.has(key)||chunkGenerationPending.has(key)||chunkGenerationQueued.has(key)||MellorNative.meshing(key))continue;", 1),
    ("function processUrgentChunkRemeshes(px,pz){", "function processUrgentChunkRemeshes(px,pz){\nif(MellorNative.enabled){MellorNative.processUrgent(px,pz);return;}", 1),
    ("function processChunkBuildQueue(px,pz,timeMs=performance.now()){",
     "function processChunkBuildQueue(px,pz,timeMs=performance.now()){\nif(MellorNative.enabled){MellorNative.processQueue(px,pz);return;}", 1),
    ("for (const name of ['pb','cb',", "for (const name of ['nvb','pb','cb',", 1),
    # drawing
    ("gl.uniformMatrix4fv(uModel, false, matrix);\ngl.bindBuffer(gl.ARRAY_BUFFER, mesh.pb);",
     "gl.uniformMatrix4fv(uModel, false, matrix);\nif (mesh.nvb) { MellorNative.draw(mesh, 0); return; }\ngl.bindBuffer(gl.ARRAY_BUFFER, mesh.pb);", 1),
    ("if (mesh.torchCount > 0) {\ngl.uniform1f(uEmission, liteShaderEnabled ? 0.72 : 0.48);",
     "if (mesh.torchCount > 0 && mesh.nvb) {\ngl.uniform1f(uEmission, liteShaderEnabled ? 0.72 : 0.48);\nMellorNative.draw(mesh, 2);\ngl.uniform1f(uEmission,0.0);\n} else if (mesh.torchCount > 0) {\ngl.uniform1f(uEmission, liteShaderEnabled ? 0.72 : 0.48);", 1),
    ("if (!mesh.glassCount) continue;", "if (!mesh.glassCount) continue;\nif (mesh.nvb) { MellorNative.draw(mesh, 1); continue; }", 1),
    # The 240 px minimum was applied per axis, which stretched the picture on short landscape screens.
    ("const scale = effectiveMobileRenderScale();", "const scale = Math.max(effectiveMobileRenderScale(), 240 / Math.max(1, Math.min(window.innerWidth, window.innerHeight)));", 1),
    # platform
    ("const audio = new Audio(src);", "const audio = MellorNative.createAudio(src);", 1),
    ("const pageHost = window.location.hostname;", "const pageHost = MellorNative.enabled ? '127.0.0.1' : window.location.hostname;", 1),
]


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    html = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
    problems = []
    for old, new, expected in HOOKS:
        # Indentation and line-ending differences are irrelevant.
        pattern = r"\r?\n[ \t]*".join(re.escape(line) for line in old.split("\n"))
        html, n = re.subn(pattern, lambda _: new, html)
        if n != expected:
            problems.append(f"expected {expected}, found {n}: {old.splitlines()[-1][:110]}")
    first = re.search(r"<script\b", html)
    if not first:
        problems.append("no <script> element")
    if problems:
        sys.exit("The game source changed; update HOOKS in this script:\n  " + "\n  ".join(problems))
    html = html[:first.start()] + '<script src="native-bridge.js"></script>\n' + html[first.start():]
    OUT.write_text(html, encoding="utf-8")
    print(f"wrote {OUT} ({len(html) // 1024} KB)")


main()
