'use strict';
// Connects the game page to the Swift engine. Loaded before the game script; the functions below
// use the game's own globals (chunks, chunkMeshes, gl, ...) when they are called.
// Without the native host every hook falls through to the original JavaScript.
const MellorNative = (() => {
  const host = window.__MELLOR_NATIVE__;
  const API = '/native/';
  const BLOCK_BYTES = 16 * 16 * 248, BORDER = 16 * 248, HEADER = 24, STRIDE = 24;
  const self = { enabled: Boolean(host), workerCount: 0 };

  function syncRequest(method, url, body) {
    const x = new XMLHttpRequest();
    x.open(method, API + url, false);
    x.overrideMimeType('text/plain; charset=x-user-defined');
    x.send(body === undefined ? null : body);
    if (x.status !== 200) throw new Error(`${url} failed (${x.status})`);
    return x.responseText;
  }
  const utf8 = raw => new TextDecoder().decode(Uint8Array.from(raw, c => c.charCodeAt(0) & 255));

  // ---- Storage: one file per key in the app, no 5 MB limit ----
  function installStorage() {
    const values = new Map(Object.entries(JSON.parse(utf8(syncRequest('GET', 'storage')))));
    const handler = window.webkit?.messageHandlers?.mellorStorage;
    const send = (key, value) => {
      // Message handlers survive an immediate page reload; a fetch would be cancelled by it.
      if (handler) handler.postMessage(value === null ? { key } : { key, value });
      else syncRequest('POST', `store?key=${encodeURIComponent(key)}${value === null ? '&remove=1' : ''}`, value === null ? '' : value);
    };
    const storage = {
      get length() { return values.size; },
      key: i => [...values.keys()][i] ?? null,
      getItem: k => values.has(String(k)) ? values.get(String(k)) : null,
      setItem(k, v) { k = String(k); v = String(v); if (values.get(k) === v) return; send(k, v); values.set(k, v); },
      removeItem(k) { k = String(k); if (values.delete(k)) send(k, null); },
      clear() { for (const k of [...values.keys()]) storage.removeItem(k); }
    };
    Object.defineProperty(window, 'localStorage', { value: storage, configurable: true });
  }

  // ---- Files: WKWebView ignores <a download>, so exports go to the share sheet ----
  function installDownloads() {
    window.showSaveFilePicker = undefined;
    const click = HTMLAnchorElement.prototype.click;
    HTMLAnchorElement.prototype.click = function () {
      if (!this.hasAttribute('download') || !/^(blob|data):/.test(this.href)) return click.call(this);
      const name = this.getAttribute('download') || 'MellorCraft';
      fetch(this.href).then(r => r.arrayBuffer())
        .then(body => fetch(`${API}export?name=${encodeURIComponent(name)}`, { method: 'POST', body }))
        .catch(e => console.warn('Export failed:', e));
    };
  }

  // ---- Music: media elements cannot stream from an app URL scheme, so play from a blob ----
  self.createAudio = src => {
    if (!self.enabled) return new Audio(src);
    const audio = new Audio();
    let stopped = false;
    const play = audio.play.bind(audio), pause = audio.pause.bind(audio);
    audio.pause = () => { stopped = true; pause(); };
    audio.play = async () => {
      if (!audio.src) {
        const r = await fetch(encodeURIComponent(src));
        if (!r.ok) throw new Error(`${src} is not in the Music folder`);
        const url = URL.createObjectURL(await r.blob());
        audio.src = url;
        audio.addEventListener('ended', () => { if (!audio.loop) URL.revokeObjectURL(url); });
      }
      if (!stopped) return play();
    };
    return audio;
  };

  // ---- World start ----
  let world = 0, epoch = 0;
  function blockTables() {
    const t = { kind: [], flags: [], shadow: [], colors: [], tiles: [], extra: [], liquid: [], tileSize: ATLAS_TILE_SIZE, stemTile: ATLAS_FLOWER_STEM_TILE };
    for (let id = 0; id < 256; id++) {
      const c = BLOCK_COLORS[id], water = isWaterBlock(id), portal = id === BLOCKS.ACTIVE_BOSS_PORTAL;
      t.kind.push(id === BLOCKS.AIR || isLavaBlock(id) || !c ? 0 : isAquaticPlant(id) ? 3 : water ? 2 : isFlowerBlock(id) ? 4 : isSaplingBlock(id) ? 5
        : isStairBlock(id) ? 6 : isBedBlock(id) ? 7 : id === BLOCKS.TORCH ? 8 : id === BLOCKS.GLASS ? 9 : 1);
      const air = id === BLOCKS.AIR, liquid = isLiquidBlock(id), plant = isPlantBlock(id), torch = id === BLOCKS.TORCH, leaf = isLeafBlock(id);
      t.flags.push((air || liquid || torch || isBedBlock(id) || isStairBlock(id) || plant || id === BLOCKS.GLASS || portal ? 1 : 0)
        | (leaf ? 2 : 0) | (id !== BLOCKS.GLASS && (air || liquid || leaf || plant || torch || portal) ? 4 : 0) | (air || plant || water ? 8 : 0));
      t.shadow.push(id !== BLOCKS.GLASS && !torch && !isBedBlock(id) && !portal && !plant && !water ? 1 : 0);
      for (const part of ['top', 'side', 'bottom']) t.colors.push(...(c ? c[part].slice(0, 3) : [1, 1, 1]));
      for (let f = 0; f < 6; f++) t.tiles.push(blockTextureTile(isStairBlock(id) ? stairGroup(id).planks : id, f) & 255);
      t.extra.push(isStairBlock(id) ? stairDirection(id) : isBedBlock(id) ? (bedDefinition(id)?.[2] || BLOCKS.RED_WOOL_BLOCK) : 0);
      t.liquid.push(isLiquidBlock(id) ? liquidHeight(id) : 1);
    }
    return t;
  }
  self.startWorld = () => {
    if (!self.enabled) return;
    epoch++; world = 0; inFlight.clear(); installed.clear();
    try {
      indexType = gl.getExtension('OES_element_index_uint');
      if (!indexType) throw new Error('32-bit indices unavailable');
      const r = JSON.parse(syncRequest('POST', 'world', JSON.stringify({ seed: Number(WORLD_SEED) || 0, worldGen: normalizeWorldGenSettings(worldGenSettings), tables: blockTables() })));
      world = r.world;
      self.workerCount = r.threads * 2;
    } catch (e) {
      console.warn('Native engine unavailable, using JavaScript:', e);
      self.enabled = false;
    }
  };

  // After repeated failures hand the running world back to the original JavaScript engine.
  let failures = 0;
  function failed(what, e) {
    console.warn(`Native ${what} failed:`, e);
    if (++failures < 8 || !self.enabled) return;
    self.enabled = false;
    const waiting = [...inFlight.keys()];
    epoch++; inFlight.clear();
    initChunkGenerationWorker();
    for (const key of waiting) if (chunkMeshes.has(key)) scheduleChunkRemesh(key);
  }

  // ---- Generation: same interface as the game's Web Workers ----
  self.createWorker = () => {
    const mine = epoch;
    const w = {
      onmessage: null, onerror: null,
      terminate() { w.onmessage = null; },
      postMessage(d) {
        if (d.type === 'init') { setTimeout(() => deliver({ type: 'ready' })); return; }
        fetch(`${API}chunk?w=${world}&x=${d.cx}&z=${d.cz}&d=${d.dim}`).then(async r => {
          const b = r.ok ? await r.arrayBuffer() : null;
          if (!b || b.byteLength !== 4 + BLOCK_BYTES) throw new Error(`chunk ${d.key}: status ${r.status}`);
          deliver({ type: 'chunk', key: d.key, dim: d.dim, cx: d.cx, cz: d.cz, maxY: new DataView(b).getInt32(0, true), buffer: b.slice(4) });
          failures = 0;
        }).catch(e => {
          deliver({ type: 'error', key: d.key, message: String(e) });
          if (mine === epoch) failed('chunk', e);
        });
      }
    };
    const deliver = data => { if (mine === epoch && w.onmessage) w.onmessage({ data }); };
    return w;
  };
  // Game code sometimes needs a chunk immediately (spawning, portals, mob placement).
  self.generateNow = (cx, cz, dim) => {
    if (self.enabled && world) {
      try {
        const s = syncRequest('GET', `chunk?w=${world}&x=${cx}&z=${cz}&d=${dim}&sync=1`);
        if (s.length === 4 + BLOCK_BYTES) {
          const chunk = new Uint8Array(BLOCK_BYTES);
          for (let i = 0; i < BLOCK_BYTES; i++) chunk[i] = s.charCodeAt(i + 4);
          chunk.generatedMaxY = (s.charCodeAt(0) & 255) | (s.charCodeAt(1) & 255) << 8;
          return chunk;
        }
      } catch (e) { console.warn('Native chunk failed:', e); }
    }
    return generateChunk(cx, cz, dim);
  };

  // ---- Meshing ----
  const SIDES = [[-1, 0], [1, 0], [0, -1], [0, 1]];
  const body = new Uint8Array(HEADER + BLOCK_BYTES + 4 * BORDER), header = new Int32Array(body.buffer, 0, 6);
  const inFlight = new Map();   // key -> outstanding requests
  const installed = new Map();  // key -> newest installed sequence number
  let sequence = 0, indexType = null, indexBuffer = null, indexQuads = 0;
  self.meshing = key => inFlight.has(key);
  const parse = key => key.split(',').map(Number);
  const inRange = (dim, cx, cz, px, pz) => dim === currentDimension && (cx - px) ** 2 + (cz - pz) ** 2 <= (fullDetailRadius() + 1) ** 2;

  function request(key, urgent) {
    const [dim, cx, cz] = parse(key), chunk = chunks.get(key), mine = epoch, seq = ++sequence;
    let mask = 0;
    body.set(chunk, HEADER);
    SIDES.forEach(([dx, dz], side) => {
      const n = chunks.get(chunkKey(dim, cx + dx, cz + dz));
      if (!n) return;
      mask |= 1 << side;
      const at = HEADER + BLOCK_BYTES + side * BORDER;
      if (side >= 2) { const from = side === 2 ? 15 * BORDER : 0; body.set(n.subarray(from, from + BORDER), at); return; }
      const edge = side === 0 ? 15 : 0;
      for (let z = 0; z < 16; z++) for (let y = 0, i = edge + z * BORDER; y < 248; y++, i += 16) body[at + z + y * 16] = n[i];
    });
    header.set([cx, cz, dim, Number(chunk.generatedMaxY) || 0, mask, 0]);
    chunkRemeshPending.delete(key);
    inFlight.set(key, (inFlight.get(key) || 0) + 1);
    const finish = () => { const n = inFlight.get(key) - 1; if (n > 0) inFlight.set(key, n); else inFlight.delete(key); };
    fetch(`${API}mesh?w=${world}${urgent ? '&urgent=1' : ''}`, { method: 'POST', body: body.slice() }).then(async r => {
      const b = r.ok ? await r.arrayBuffer() : null;
      if (!b || b.byteLength < HEADER + 256) throw new Error(`mesh ${key}: status ${r.status}`);
      if (mine !== epoch) return;
      finish();
      if ((installed.get(key) || 0) < seq) { if (install(key, dim, cx, cz, upload(b, dim, cx, cz, mask))) installed.set(key, seq); }
      if (!inFlight.size) installed.clear(); // order only matters while requests overlap
    }).catch(e => {
      if (mine !== epoch) return;
      finish();
      if (chunks.has(key)) install(key, dim, cx, cz, buildChunkMesh(cx, cz, dim));
      failed('mesh', e);
    });
  }

  function upload(b, dim, cx, cz, mask) {
    const [count, glassCount, torchCount, lightCount, fluidCount] = new Int32Array(b, 0, 6);
    const lights = new Float32Array(b, HEADER + 256, lightCount * 3), fluidAt = HEADER + 256 + lightCount * 12;
    const fluid = new Int32Array(b, fluidAt, fluidCount * 3), vertexAt = fluidAt + fluidCount * 12, total = count + glassCount + torchCount;
    let nvb = null;
    if (total) {
      nvb = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, nvb);
      gl.bufferData(gl.ARRAY_BUFFER, new Uint8Array(b, vertexAt, total * STRIDE), gl.STATIC_DRAW);
      reserveIndices(Math.max(count, glassCount, torchCount) / 4);
    }
    const torchLights = [];
    for (let i = 0; i < lights.length; i += 3) torchLights.push([lights[i], lights[i + 1], lights[i + 2]]);
    if (fluidCount && isMobHostForDimension(0)) for (let i = 0; i < fluid.length; i += 3) queueFluidUpdate(fluid[i], fluid[i + 1], fluid[i + 2], dim);
    return { nvb, count, glassCount, torchCount, torchLights, shadowTop: new Uint8Array(b.slice(HEADER, HEADER + 256)), empty: !total, neighborMask: mask,
      dim, cx, cz, centerX: cx * 16 + 8, centerZ: cz * 16 + 8 };
  }

  function install(key, dim, cx, cz, mesh) {
    if (!chunks.has(key) || !inRange(dim, cx, cz, Math.floor(player.x / 16), Math.floor(player.z / 16))) { disposeChunkMesh(mesh); return false; }
    const previous = chunkMeshes.get(key);
    chunkMeshes.set(key, mesh);
    chunkMeshRevision++;
    SIDES.forEach(([dx, dz], side) => {
      const other = chunkKey(dim, cx + dx, cz + dz), n = chunkMeshes.get(other);
      if (!n) return;
      // Border faces were meshed against an unloaded neighbour: redo whichever side lacked the other.
      if (n.neighborMask !== undefined && !(n.neighborMask & 1 << (side ^ 1))) scheduleChunkRemesh(other);
      if (mesh.neighborMask !== undefined && !(mesh.neighborMask & 1 << side)) scheduleChunkRemesh(key);
    });
    if (previous) disposeChunkMesh(previous);
    travelChunkPriority.delete(key);
    if (key === pendingPortalArrivalKey) { pendingPortalArrivalKey = null; dimensionTransitionInProgress = false; }
    return true;
  }

  self.processUrgent = (px, pz) => {
    while (urgentChunkRemeshHead < urgentChunkRemeshQueue.length) {
      const key = urgentChunkRemeshQueue[urgentChunkRemeshHead++]; urgentChunkRemeshSet.delete(key);
      if (!chunkRemeshPending.has(key)) continue;
      const [dim, cx, cz] = parse(key);
      if (!chunks.has(key) || !inRange(dim, cx, cz, px, pz)) { chunkRemeshPending.delete(key); continue; }
      request(key, true);
    }
    urgentChunkRemeshQueue = []; urgentChunkRemeshHead = 0;
  };
  self.processQueue = (px, pz) => {
    const limit = self.workerCount;
    while (chunkBuildHead < chunkBuildQueue.length && inFlight.size < limit) {
      const key = chunkBuildQueue[chunkBuildHead++]; chunkBuildSet.delete(key);
      if (chunkMeshes.has(key) && !chunkRemeshPending.has(key)) continue;
      const [dim, cx, cz] = parse(key);
      if (!inRange(dim, cx, cz, px, pz)) continue;
      if (!chunks.has(key)) {
        if (!chunkGenerationFallBack.has(key)) { queueChunkBuild(key, travelChunkPriority.has(key)); continue; }
        // The background request failed: build this one directly, at most one per frame.
        chunkGenerationFallBack.delete(key);
        const chunk = applySharedEditsToChunk(self.generateNow(cx, cz, dim), cx, cz, dim);
        chunks.set(key, chunk); scanGeneratedDungeonSpawners(chunk, cx, cz, dim);
        request(key, false);
        break;
      }
      request(key, false);
    }
    if (chunkBuildHead > 256 && chunkBuildHead * 2 > chunkBuildQueue.length) { chunkBuildQueue = chunkBuildQueue.slice(chunkBuildHead); chunkBuildHead = 0; }
    dispatchNextChunkGeneration();
  };

  // ---- Drawing: one interleaved buffer per chunk, quads through a shared index buffer ----
  function reserveIndices(quads) {
    if (quads <= indexQuads && indexBuffer) return;
    indexQuads = Math.max(8192, Math.ceil(quads * 1.5));
    const data = new Uint32Array(indexQuads * 6);
    for (let q = 0, i = 0, v = 0; q < indexQuads; q++, v += 4) { data[i++] = v; data[i++] = v + 1; data[i++] = v + 2; data[i++] = v; data[i++] = v + 2; data[i++] = v + 3; }
    indexBuffer = indexBuffer || gl.createBuffer();
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indexBuffer);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, data, gl.STATIC_DRAW);
  }
  // part: 0 opaque, 1 water and glass, 2 torches
  self.draw = (mesh, part) => {
    const first = part === 0 ? 0 : part === 1 ? mesh.count : mesh.count + mesh.glassCount;
    const count = part === 0 ? mesh.count : part === 1 ? mesh.glassCount : mesh.torchCount, at = first * STRIDE;
    gl.bindBuffer(gl.ARRAY_BUFFER, mesh.nvb);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indexBuffer);
    gl.vertexAttribPointer(aPosition, 3, gl.FLOAT, false, STRIDE, at); gl.enableVertexAttribArray(aPosition);
    gl.vertexAttribPointer(aNormal, 3, gl.BYTE, true, STRIDE, at + 16); gl.enableVertexAttribArray(aNormal);
    if (texturesEnabled && part !== 1) { gl.disableVertexAttribArray(aColor); gl.vertexAttrib3f(aColor, 1, 1, 1); }
    else { gl.vertexAttribPointer(aColor, 3, gl.UNSIGNED_BYTE, true, STRIDE, at + 12); gl.enableVertexAttribArray(aColor); }
    gl.uniform1f(uTextureEnabled, texturesEnabled ? 1 : 0); gl.uniform1f(uTextureTintMode, 0);
    if (texturesEnabled) { gl.vertexAttribPointer(aTexCoord, 2, gl.UNSIGNED_SHORT, true, STRIDE, at + 20); gl.enableVertexAttribArray(aTexCoord); }
    else { gl.disableVertexAttribArray(aTexCoord); gl.vertexAttrib2f(aTexCoord, 0, 0); }
    gl.drawElements(gl.TRIANGLES, count / 4 * 6, gl.UNSIGNED_INT, 0);
  };

  self.cores = fallback => host?.cores || fallback;
  self.renderDistance = fallback => !host ? fallback : host.memoryGB >= 5.5 ? 6 : host.memoryGB >= 3.5 ? 5 : 4;

  if (self.enabled) {
    try { installStorage(); } catch (e) { console.warn('Native storage unavailable:', e); }
    installDownloads();
  }
  return self;
})();
