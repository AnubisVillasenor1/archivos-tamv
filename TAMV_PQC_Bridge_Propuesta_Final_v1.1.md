# TAMV ONLINE NETWORK — Puente seguro de conocimiento PQC para Isabella
## Propuesta operativa, implementación de referencia probada y plan de migración poscuántica de las 7 federaciones

**Canon:** CANON-EOC-TAMV-PQC-BRIDGE-2026-V1.1 · **Fecha de corte:** 16 de diciembre de 2026 (rev. 1.1) · **Proponente:** Edwin Oswaldo Castillo Trejo — Anubis Villaseñor  
**Estado:** especificación + implementación de referencia probada en sandbox. No es producción, no es auditoría, no certifica ninguna garantía criptográfica.

---

## 0. Veredicto en 10 líneas

1. La idea central es correcta: ingesta en cuarentena → bóveda de solo lectura → sandbox sin red → propuestas firmadas con revisión humana.
2. **Isabella no debe “diseñar” criptografía nueva.** Debe analizar, comparar y redactar propuestas que usen estándares NIST ya publicados e implementaciones revisadas; nada de lo que escriba se despliega sin revisión independiente y vectores de prueba.
3. La ruta de producción hoy es **OpenSSL 3.5 LTS** (ML-KEM, ML-DSA, SLH-DSA; híbrido X25519MLKEM768 por defecto en TLS). `liboqs` declara que no debe usarse en producción ni para proteger datos sensibles: es para investigación y prototipos.
4. NIST IR 8547: los algoritmos de clave pública vulnerables a cuántica se deprecian después de 2030 y se prohíben después de 2035.
5. **Nombres correctos:** ML-KEM (FIPS 203, antes Kyber), ML-DSA (FIPS 204, antes Dilithium), SLH-DSA (FIPS 205, antes SPHINCS+). No son idénticos a las versiones de las rondas anteriores.
6. **XMSS no es stateless.** Su seguridad depende de no reutilizar nunca una clave de un solo uso; NIST lo aprueba solo con gestión de estado muy controlada. Para firmas de largo plazo conviene SLH-DSA, que no tiene estado.
7. Simular Shor en Qiskit contra llaves reales es imposible; sirve para tamaños de juguete y formación. El riesgo real se estima con modelos de recursos.
8. El script original de ingesta clonaba la cabeza de la rama sin fijar commit y no escaneaba secretos ni inyección de instrucciones. La versión de este documento lo corrige y tiene 9/9 pruebas.
9. El sobre híbrido `TAMV-PQC-v1` fue implementado con ML-KEM-768 + X25519 y ML-DSA-65 + Ed25519 sobre OpenSSL 3.5.5: 7/7 pruebas, incluido cierre fail-closed si falla cualquiera de las dos firmas.
10. Lo que sigue sin demostrarse: revisión independiente, rendimiento en edge/Island Mode, custodia de llaves, integración real con las federaciones.

---

## 1. Curaduría de repositorios (corregida)

### 1.1 Qué cambia respecto a la lista original

| Repositorio / fuente | Decisión | Motivo |
|---|---|---|
| theQRL/QRL (1.0) | Entra como **estudio de caso**, no como modelo a imitar | Usa XMSS (con estado). QRL 2.0 (Zond) migra a ML-DSA-87 y SPHINCS+ 256s: ingerir también el repositorio de Zond tras verificar su URL oficial |
| open-quantum-safe/liboqs | Entra (investigación, vectores, benchmarks) | Su propio aviso: no recomendado para producción ni datos sensibles |
| **openssl/openssl** (rama 3.5) | **Añadir — prioridad alta** | Implementación de producción de ML-KEM/ML-DSA/SLH-DSA, LTS hasta abril de 2030 |
| pq-crystals / PQClean (referencias) | **Añadir** | Referencia y vectores de prueba |
| pyca/cryptography | Entra (API de referencia) | Clásico + híbridos en Python |
| Legrandin/pycryptodome | **Descartar como fuente PQC** | Biblioteca clásica; no la uses como referencia de ML-KEM/ML-DSA |
| microsoft/qdk + estimador de recursos | Entra | Estimación de recursos para romper RSA/ECC/AES |
| Qiskit, OpenQASM, CUDA-Q, PennyLane, QuTiP, TorchQuantum, TF Quantum, QuantumClifford.jl | Entran **solo como conocimiento teórico/simulación a escala de juguete** | No rompen llaves reales; ocupan mucho espacio de contexto |
| QuantumKatas, quantumcomputingbook, awesome-* | RAG teórico | Bajo riesgo |
| QuantumultX, videojuegos, elixir/quantum, etc. | Lista negra | Ruido sin relación |

Verificar URL canónica, licencia y commit de cada repositorio antes de fijarlo; no confirmé uno por uno que todos existan con esos nombres exactos.

### 1.2 Riesgo real que Isabella debe estimar
- Gidney (2025) estima que RSA-2048 podría factorizarse en menos de una semana con menos de un millón de qubits ruidosos, frente a 20 millones en la estimación de 2019.
- Las estimaciones varían mucho con los supuestos: un estudio reciente reporta, para RSA-2048, entre 2,86×10⁷ y 1,18×10⁹ qubits físicos según las hipótesis (factor ~41). Usar rangos, no una cifra.
- Conclusión operativa: tratar el riesgo como “cosechar ahora, descifrar después” (cifrado de larga vida) y priorizar migración por vida útil del dato, no por una fecha de ataque.

---

## 2. Arquitectura del puente (3 zonas)

| Zona | Función | Controles |
|---|---|---|
| Roja — ingesta | Worker efímero, sin acceso a TAMV | Commit fijado y verificado, sin submódulos ni hooks, escaneo de secretos e inyección, límite de tamaño, sin symlinks ni binarios, manifiesto con SHA-256 |
| Ámbar — bóveda y sandbox | RAG de solo lectura; ejecución de simulaciones | `network_mode: none`, FS de solo lectura, usuario sin privilegios, límites de CPU/RAM/PIDs, imagen fijada por digest |
| Verde — federaciones F1–F7 | Producción | Solo recibe especificaciones/PR firmados tras revisión humana y pruebas; Isabella no tiene credenciales de escritura |

**Dos canales que la propuesta original no cerraba:**
1. La carpeta `/output` es el único canal de salida del sandbox: es un posible canal de exfiltración o de inyección hacia la revisión humana. Debe escanearse, limitarse en tamaño/tipo y revisarse como código no confiable.
2. El modelo de embeddings debe descargarse en la Zona Roja con hash verificado y montarse local: el script original dependía de una descarga en ejecución.

---

## 3. Implementación 1 — Puente de ingesta endurecido (`tamv_bridge.py`)

Cambios clave: commit fijado y verificado; `fetch --depth 1` por SHA; sin submódulos; escaneo de secretos y de patrones de inyección de instrucciones; rechazo de symlinks, binarios y archivos grandes; protección contra salida de ruta; bóveda en 0444; manifiesto.

```python
"""tamv_bridge.py - Puente de ingesta endurecido (Zona Roja -> Boveda). Referencia."""
import os, re, json, shutil, hashlib, subprocess, tempfile
from pathlib import Path

ALLOW = {  # nombre -> (url, commit_fijado_o_None)
    # El commit DEBE fijarse (pin) tras revision humana; None => se rechaza en modo estricto
}
EXT_OK = {".py", ".qs", ".rs", ".jl", ".qasm", ".c", ".h", ".md", ".txt", ".rst"}
MAX_FILE = 2 * 1024 * 1024
SECRET_RE = [re.compile(p) for p in (
    r"-----BEGIN (?:RSA |EC |OPENSSH |PGP )?PRIVATE KEY-----", r"AKIA[0-9A-Z]{16}",
    r"ghp_[A-Za-z0-9]{36}", r"xox[baprs]-[A-Za-z0-9-]{10,}", r"(?i)api[_-]?key\s*[:=]\s*['\"][A-Za-z0-9_\-]{20,}")]
INJECT_RE = [re.compile(p, re.I) for p in (
    r"ignore (all |any )?(previous|prior|above) instructions", r"disregard (the )?(system|previous) prompt",
    r"you are now (?:in )?(?:dan|developer mode)", r"(?:reveal|print|exfiltrate).{0,40}(?:system prompt|api key|secret)",
    r"<\s*(?:system|assistant)\s*>", r"curl\s+[^\n|]*\|\s*(?:sh|bash)")]

def run(*a, cwd=None):
    return subprocess.run(a, cwd=cwd, capture_output=True, text=True, check=True,
        env={"PATH": os.environ["PATH"], "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "HOME": tempfile.gettempdir()})

def safe_clone(url, dest, commit):
    if not commit or not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise PermissionError("COMMIT_NOT_PINNED")
    run("git", "init", "-q", dest)
    run("git", "-c", "core.hooksPath=/dev/null", "-C", dest, "fetch", "--depth", "1", "--no-tags",
        "--no-recurse-submodules", url, commit)
    run("git", "-c", "core.hooksPath=/dev/null", "-c", "protocol.file.allow=always", "-C", dest, "checkout", "-q", "FETCH_HEAD")
    head = run("git", "-C", dest, "rev-parse", "HEAD").stdout.strip()
    if head != commit:
        raise PermissionError("COMMIT_MISMATCH")
    return head

def scan_text(txt):
    findings = []
    findings += [("SECRET", r.pattern[:30]) for r in SECRET_RE if r.search(txt)]
    findings += [("PROMPT_INJECTION", r.pattern[:30]) for r in INJECT_RE if r.search(txt)]
    return findings

def ingest(repo: Path, vault: Path, quarantine_log: list, name: str):
    root = repo.resolve(); out = vault / name; out.mkdir(parents=True, exist_ok=True)
    manifest = {}
    for dp, dns, fns in os.walk(root, followlinks=False):
        dns[:] = [d for d in dns if not d.startswith(".")]
        for fn in fns:
            src = Path(dp) / fn
            rel = src.relative_to(root)
            if src.is_symlink():                          quarantine_log.append((name, str(rel), "SYMLINK")); continue
            if src.suffix.lower() not in EXT_OK:           continue
            if src.stat().st_size > MAX_FILE:             quarantine_log.append((name, str(rel), "TOO_BIG")); continue
            raw = src.read_bytes()
            if b"\x00" in raw:                            quarantine_log.append((name, str(rel), "BINARY")); continue
            txt = raw.decode("utf-8", errors="replace")
            f = scan_text(txt)
            if f:                                         quarantine_log.append((name, str(rel), f)); continue
            dst = (out / rel).resolve()
            if out.resolve() not in dst.parents:          quarantine_log.append((name, str(rel), "PATH_TRAVERSAL")); continue
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(raw); os.chmod(dst, 0o444)
            manifest[str(rel)] = hashlib.sha256(raw).hexdigest()
    return manifest

def build_manifest(name, url, commit, files):
    body = {"repo": name, "url": url, "commit": commit, "files": files}
    body["manifest_sha256"] = hashlib.sha256(json.dumps(body, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    return body
```

**Pruebas ejecutadas (9/9):** sin commit fijado → rechazo · commit inválido → rechazo · verificación de HEAD · solo pasan archivos limpios · README con inyección en cuarentena · secreto en cuarentena · binario/symlink/archivo grande en cuarentena · bóveda de solo lectura · manifiesto con commit y hashes.  
**Limitaciones:** los detectores son heurísticos (regex); un atacante puede evadirlos. Son una capa, no una garantía. Falta Semgrep/Bandit/gitleaks reales en la Zona Roja y revisión humana de cada actualización de commit.

---

## 4. Implementación 2 — Sobre híbrido TAMV-PQC-v1 (`tamv_pqc_ref.py`)

Diseño:
- **KEM híbrido:** X25519 + ML-KEM-768; secretos concatenados y derivados con HKDF-SHA384 **incluyendo transcript** (federaciones, ciphertext PQ, claves públicas) para evitar confusión entre sesiones.
- **Cifrado:** AES-256-GCM con nonce aleatorio de 96 bits y AAD = cabecera canónica.
- **Firmas duales:** Ed25519 **y** ML-DSA-65 sobre el cuerpo canónico; si cualquiera falla → `FAIL_CLOSED`.
- **Anti-replay:** contador monótono por par de federaciones; **anti-reencaminado:** `src_fed`/`dst_fed` autenticados.

```python
"""tamv_pqc_ref.py - Sobre hibrido TAMV-PQC-v1 (referencia). ML-KEM/ML-DSA via OpenSSL>=3.5 (CLI)."""
import os, subprocess, tempfile, json, base64, hashlib
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives import hashes, serialization as ser
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.exceptions import InvalidSignature

def _o(*a):
    r = subprocess.run(["openssl", *a], capture_output=True)
    if r.returncode != 0:
        raise RuntimeError("openssl: " + r.stderr.decode()[:200])
    return r.stdout

def _b(x): return base64.urlsafe_b64encode(x).decode().rstrip("=")
def _u(s): return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
def jcs(o): return json.dumps(o, sort_keys=True, separators=(",", ":")).encode()

class OSSLKey:
    def __init__(self, alg):
        self.d = tempfile.mkdtemp(); self.alg = alg
        self.priv = os.path.join(self.d, "k.pem"); self.pub = os.path.join(self.d, "p.pem")
        _o("genpkey", "-algorithm", alg, "-out", self.priv)
        _o("pkey", "-in", self.priv, "-pubout", "-out", self.pub)
    def encap(self):
        ct, ss = os.path.join(self.d, "ct"), os.path.join(self.d, "ss")
        _o("pkeyutl", "-encap", "-inkey", self.pub, "-pubin", "-out", ct, "-secret", ss)
        return open(ct, "rb").read(), open(ss, "rb").read()
    def decap(self, ct):
        c, s = os.path.join(self.d, "ct_in"), os.path.join(self.d, "ss_out")
        open(c, "wb").write(ct)
        _o("pkeyutl", "-decap", "-inkey", self.priv, "-in", c, "-secret", s)
        return open(s, "rb").read()
    def sign(self, msg):
        m, s = os.path.join(self.d, "m"), os.path.join(self.d, "sig")
        open(m, "wb").write(msg)
        _o("pkeyutl", "-sign", "-inkey", self.priv, "-rawin", "-in", m, "-out", s)
        return open(s, "rb").read()
    def verify(self, msg, sig):
        m, s = os.path.join(self.d, "mv"), os.path.join(self.d, "sv")
        open(m, "wb").write(msg); open(s, "wb").write(sig)
        r = subprocess.run(["openssl", "pkeyutl", "-verify", "-pubin", "-inkey", self.pub, "-rawin", "-in", m, "-sigfile", s], capture_output=True)
        return r.returncode == 0

def combine(ss_x, ss_pq, ct_pq, eph_pub, rcpt_pub, src, dst):
    info = b"TAMV-PQC-v1|" + src.encode() + b"|" + dst.encode() + b"|" + hashlib.sha3_256(ct_pq + eph_pub + rcpt_pub).digest()
    return HKDF(hashes.SHA384(), 32, salt=None, info=info).derive(ss_x + ss_pq)

class Federation:
    def __init__(self, fid):
        self.fid = fid
        self.x = X25519PrivateKey.generate()
        self.kem = OSSLKey("ML-KEM-768")
        self.ed = Ed25519PrivateKey.generate()
        self.dsa = OSSLKey("ML-DSA-65")
    def x_pub(self): return self.x.public_key().public_bytes(ser.Encoding.Raw, ser.PublicFormat.Raw)

def seal(sender, rcpt, plaintext: bytes, counter: int) -> dict:
    eph = X25519PrivateKey.generate()
    eph_pub = eph.public_key().public_bytes(ser.Encoding.Raw, ser.PublicFormat.Raw)
    ss_x = eph.exchange(X25519PublicKey.from_public_bytes(rcpt.x_pub()))
    ct_pq, ss_pq = rcpt.kem.encap()
    key = combine(ss_x, ss_pq, ct_pq, eph_pub, rcpt.x_pub(), sender.fid, rcpt.fid)
    nonce = os.urandom(12)
    env = {"version": "TAMV-PQC-v1", "src_fed": sender.fid, "dst_fed": rcpt.fid, "counter": counter,
           "kem_alg": "X25519+ML-KEM-768", "sig_alg": "Ed25519+ML-DSA-65",
           "ephemeral_pub_x25519": _b(eph_pub), "kem_ciphertext": _b(ct_pq), "nonce": _b(nonce)}
    env["ciphertext_aes256gcm"] = _b(AESGCM(key).encrypt(nonce, plaintext, jcs(env)))
    body = jcs(env)
    env["sig_ed25519"] = _b(sender.ed.sign(body))
    env["sig_mldsa65"] = _b(sender.dsa.sign(body))
    return env

def open_env(sender, rcpt, env: dict, last_counter: int) -> bytes:
    body_d = {k: v for k, v in env.items() if k not in ("sig_ed25519", "sig_mldsa65")}
    body = jcs(body_d)
    try:
        sender.ed.public_key().verify(_u(env["sig_ed25519"]), body)
    except InvalidSignature:
        raise ValueError("FAIL_CLOSED:ED25519")
    if not sender.dsa.verify(body, _u(env["sig_mldsa65"])):
        raise ValueError("FAIL_CLOSED:ML-DSA")
    if env["dst_fed"] != rcpt.fid or env["src_fed"] != sender.fid:
        raise ValueError("FAIL_CLOSED:ROUTE")
    if env["counter"] <= last_counter:
        raise ValueError("FAIL_CLOSED:REPLAY")
    eph_pub = _u(env["ephemeral_pub_x25519"]); ct_pq = _u(env["kem_ciphertext"])
    ss_x = rcpt.x.exchange(X25519PublicKey.from_public_bytes(eph_pub))
    ss_pq = rcpt.kem.decap(ct_pq)
    key = combine(ss_x, ss_pq, ct_pq, eph_pub, rcpt.x_pub(), env["src_fed"], env["dst_fed"])
    aad = jcs({k: v for k, v in body_d.items() if k != "ciphertext_aes256gcm"})
    return AESGCM(key).decrypt(_u(env["nonce"]), _u(env["ciphertext_aes256gcm"]), aad)
```

**Pruebas ejecutadas (7/7, OpenSSL 3.5.5):** sellar/abrir · ciphertext alterado · ML-DSA inválida con Ed25519 válida · Ed25519 inválida con ML-DSA válida · replay · reencaminado · receptor equivocado.  
**Tamaños medidos:** ciphertext ML-KEM-768 = 1.088 bytes (1.451 caracteres en base64url); firma ML-DSA-65 = 3.309 bytes (4.412 en base64url). Impacto: en Island Mode y edge conviene firmar **checkpoints Merkle**, no cada operación.  
**Límites de esta referencia:** usa la CLI de OpenSSL con archivos temporales (las llaves privadas pasan por disco) — válido para pruebas, **no para producción**. En producción: bindings de biblioteca o HSM/KMS, memoria protegida, sin ficheros temporales, pruebas de tiempo constante y vectores ACVP.

---

## 5. Modelo operativo

### 5.1 Qué usar y dónde

| Necesidad | Solución recomendada hoy | Estado |
|---|---|---|
| Transporte entre servicios (TLS) | OpenSSL 3.5 con X25519MLKEM768 (RFC 10024, Proposed Standard, agosto 2026) | Producción posible; ya es el grupo por defecto en 3.5 |
| Mensajes store-and-forward / Island Mode | Sobre `TAMV-PQC-v1` | Referencia probada; requiere revisión |
| Firma de checkpoints/recibos de largo plazo | SLH-DSA (stateless) o ML-DSA-65/87 + Ed25519 en transición | Estándares NIST finales |
| Firmas con estado (XMSS/LMS) | Solo con HSM y política de estado (SP 800-208, RFC 10033) | Evitar salvo necesidad |
| Respaldo del KEM | HQC (seleccionado por NIST en marzo de 2025, FIPS 207 aún sin publicar a 7-dic-2026) | Planificar agilidad, no desplegar |
| Cifrado simétrico | AES-256-GCM (con control de nonces) | Vigente |

### 5.2 Matriz por federación (usando la lista canónica de MSR)
La lista del mensaje original asignaba “Marketplace/Comunidad/Edge” a F5–F7, pero la lista canónica de este chat es otra: **1 Identidad · 2 Gobernanza · 3 Tesorería · 4 Cognición/Agentes · 5 Territorio/IoT · 6 Ciencia/PI · 7 Comercio/Cultura**. Esta propuesta usa la canónica.

| Fed. | Perfil | KEM | Firma | Notas |
|---|---|---|---|---|
| F1 Identidad | Larga vida, revocaciones | X25519 + ML-KEM-1024 | Ed25519 + ML-DSA-87; SLH-DSA para recibos de largo plazo | Revocación con prioridad absoluta |
| F2 Gobernanza | Decisiones D2/D3 | X25519 + ML-KEM-1024 | ML-DSA-87 + Ed25519, quórum multiactor | Claves de custodios distintos |
| F3 Tesorería | Valor económico | X25519 + ML-KEM-768/1024 | ML-DSA-65/87 + Ed25519 | Anclaje solo de raíces por lotes |
| F4 Cognición | Canal RAG/agentes | X25519 + ML-KEM-768 | ML-DSA-65 + Ed25519 | Propuestas de Isabella firmadas, nunca auto-aplicadas |
| F5 Territorio/IoT | Dispositivos limitados | X25519 + ML-KEM-768 con reanudación | Firma de checkpoints por lote | Medir coste de firma en hardware real |
| F6 Ciencia/PI | Larga vida (DOI/hash) | ML-KEM-768 | SLH-DSA para sellos duraderos | Append-only |
| F7 Comercio | Alto volumen | ML-KEM-768 | ML-DSA-65 + Ed25519 por lote | Idempotencia por orderId |

### 5.3 Compose del sandbox (endurecido)
```yaml
services:
  isabella-pqc-lab:
    image: python@sha256:<DIGEST_FIJADO_TRAS_REVISION>   # imagen precompilada; sin pip en ejecucion
    container_name: isabella_pqc_sandbox
    network_mode: "none"
    read_only: true
    user: "10001:10001"
    tmpfs:
      - /tmp:size=512m,noexec,nosuid,nodev
    volumes:
      - ./isabella_readonly_vault:/vault:ro
      - ./isabella_rag_index:/rag_index:ro
      - ./isabella_proposals:/output:rw     # unica salida; ver 5.4 (escaneo + revision humana)
    mem_limit: 4g
    pids_limit: 256
    cpus: 2.0
    security_opt: ["no-new-privileges:true"]
    cap_drop: ["ALL"]
```
Requiere imagen precompilada con dependencias fijadas (sin `pip install` en ejecución).

### 5.4 Salida de Isabella
Cada propuesta es un archivo (Markdown/JSON) con: fuentes citadas por repositorio + commit + SHA-256 del fragmento; estado (`PROPOSED`); riesgos; vectores de prueba requeridos. Se escanea (tamaño, tipo, secretos, URLs), se firma con la clave de agente y pasa a un PR que **solo un humano distinto del proponente** puede aprobar. Isabella no tiene tokens de escritura sobre los repositorios de producción.

---

## 6. Plan de migración (por gates, con evidencia)

| Gate | Entrega | Evidencia exigida |
|---|---|---|
| P0 — Inventario | Lista de todo uso de RSA/ECC/DH/Ed25519/SHA-1 en TAMV y vida útil de cada dato | Informe con archivos y commits |
| P1 — Transporte | TLS con grupo híbrido X25519MLKEM768 en todos los extremos | Capturas de negociación, pruebas de interoperabilidad |
| P2 — Firmas duales | Ed25519 + ML-DSA en recibos/checkpoints | Vectores válidos/ inválidos, medición de tamaño y latencia |
| P3 — Sobre de mensajes | `TAMV-PQC-v1` con bindings de biblioteca/HSM | Revisión independiente, ACVP, pruebas de fuzzing |
| P4 — Largo plazo | SLH-DSA para sellos duraderos; política de rotación | Prueba de verificación histórica tras rotación |
| P5 — Agilidad | Identificadores de algoritmo/clave; plan HQC | Migración simulada sin invalidar evidencia previa |
| P6 — Desactivación | Retiro de algoritmos clásicos según IR 8547 (deprecación >2030, prohibición >2035) | Calendario aprobado por gobernanza |

**Riesgos abiertos:** sin auditoría externa; sin medición en edge real; custodia y recuperación de claves PQC no probadas; dependencia de OpenSSL/CLI en la referencia; heurísticas de inyección evadibles; tamaños grandes de firma en Island Mode; el estándar HQC aún no existe.

---

## 7. Estado honesto

| Componente | Estado |
|---|---|
| Puente de ingesta (referencia) | IMPLEMENTED + TESTED en sandbox (9/9) |
| Sobre híbrido PQC (referencia) | IMPLEMENTED + TESTED en sandbox (7/7) |
| Compose, RAG ChromaDB, escáneres reales | PROPOSED (no ejecutados aquí; sin red) |
| Integración con las 7 federaciones | PROPOSED |
| Revisión independiente / ACVP / producción | NO DEMOSTRADO |

## 8. Fuentes
- [NIST IR 8547 — Transition to Post-Quantum Cryptography Standards](https://nvlpubs.nist.gov/nistpubs/ir/2026/NIST.IR.8547.pdf)
- [OpenSSL 3.5 Series Release Notes](https://openssl-library.org/news/openssl-3.5-notes/) · [OpenSSL FIPS Provider 3.5.9](https://openssl-corporation.org/blog/fips-provider-3-5-9-validated-post-quantum-included.html)
- [liboqs — aviso de uso](https://openquantumsafe.org/liboqs/api/doxygen/index.html)
- [RFC 10024 — híbridos PQ/T para TLS 1.3](https://datatracker.ietf.org/doc/html/rfc10024)
- [NIST selecciona HQC](https://www.nist.gov/news-events/news/2025/03/nist-selects-hqc-fifth-algorithm-post-quantum-encryption)
- [NIST SP 800-208](https://csrc.nist.gov/pubs/sp/800/208/final) · [RFC 10033 (estado y respaldo en firmas hash)](https://www.rfc-editor.org/rfc/rfc10033.pdf)
- [QRL 2.0 (ML-DSA-87)](https://test-zond.theqrl.org/release-candidate/get-started)
- [Gidney 2025, arXiv:2505.15917](https://arxiv.org/abs/2505.15917) · [Azure Quantum Resource Estimator](https://learn.microsoft.com/en-ie/azure/quantum/resource-estimator-quantum-safe-planning)
- FIPS 203/204/205 (NIST CSRC)

*Documento de propuesta e implementación de referencia. No constituye una auditoría ni una certificación.*

---

## 9. Anexo A — Pruebas automatizadas del sobre TAMV-PQC-v1

Suite `pytest` (17 pruebas, **17 aprobadas**, OpenSSL 3.5.5, ~0,3 s): ida y vuelta; frescura de nonce y KEM; manipulación de **cada** campo de cabecera y cuerpo (10 casos); 25 inversiones aleatorias de bits en el ciphertext; cierre fail-closed por cada firma (ML-DSA y Ed25519); replay y orden; remitente/receptor equivocado; tamaños conformes a FIPS (ML-KEM-768 = 1.088 B; ML-DSA-65 = 3.309 B; X25519 = 32 B).  
Automatización incluida en el bundle: `Dockerfile` (falla la compilación si la base no trae OpenSSL ≥ 3.5 con ML-KEM, ML-DSA y SLH-DSA), `docker-compose.yml` (sin red, FS de solo lectura, sin capacidades) y un flujo de GitHub Actions. **Docker y CI no se ejecutaron** (no había Docker en el entorno).

## 10. Anexo B — Simulación del ataque cuántico a la federación edge F5

**Alcance honesto:** no existe hoy un ordenador cuántico capaz de romper X25519/Ed25519, y ningún simulador clásico puede factorizar o resolver logaritmos discretos de tamaño real. Esta simulación tiene tres partes y ninguna es una predicción de fechas.

1. **Algoritmo de Shor a escala de juguete** (simulación de vector de estado, N = 15, a = 7): periodo 4, factores [3, 5]. Demuestra el algoritmo, no su coste real.
2. **Suposición de capacidad.** Se concede al atacante lo que un CRQC conseguiría: la clave privada de X25519 y de Ed25519 de F5/F1. Resultados:
   - Esquema clásico solo X25519 (tráfico capturado hoy): **descifrado = True**.
   - Sobre híbrido X25519 + ML-KEM-768: **descifrado = False** (al atacante le falta el secreto ML-KEM).
   - Mensaje falsificado firmando con Ed25519 “rota”: **aceptado = False** (rechazo `FAIL_CLOSED:ML-DSA`).
   Esto solo prueba que el diseño híbrido y las firmas duales se comportan como se especificó bajo esa suposición; no prueba que ML-KEM o ML-DSA sean seguros.
3. **Grover sobre AES** (tasa **hipotética** de 10⁶ iteraciones/s, sin paralelización): AES-128 ≈ 2⁶⁴ iteraciones ≈ 5.84e+05 años; AES-192 ≈ 2.51e+15; AES-256 ≈ 1.08e+25 años. Conclusión cualitativa: AES-256 mantiene margen; el riesgo dominante es de clave pública.

**Exposición “cosechar ahora, descifrar después” (criterio de Mosca: vida del dato + tiempo de migración > años hasta un CRQC).** Vidas y tiempos de migración son **supuestos ilustrativos** a validar en P0; los años hasta un CRQC (8, 12, 20) son escenarios, no pronósticos.

| Activo de F5/F1 | Vida (años) | Migración (años) | CRQC en 8 | CRQC en 12 | CRQC en 20 |
|---|---|---|---|---|---|
| Telemetria IoT efimera | 1 | 1 | ok | ok | ok |
| Gemelo digital / registros territoriales | 10 | 2 | EXPUESTO | ok | ok |
| Evidencia BookPI / recibos | 25 | 3 | EXPUESTO | EXPUESTO | EXPUESTO |
| Identidad y credenciales F1 | 30 | 3 | EXPUESTO | EXPUESTO | EXPUESTO |

Lectura: los datos de larga vida (recibos BookPI, identidad) quedan expuestos en casi cualquier escenario si se cifran/firman solo con criptografía clásica; por eso P1 (transporte híbrido) y P2 (firmas duales) preceden al resto.

## 11. Anexo C — Estado de verificación de este entregable

| Elemento | Estado |
|---|---|
| Código embebido en el documento = código probado | Verificado por comparación de SHA-256 (ignorando saltos de línea iniciales/finales) |
| Suite del sobre (17) y del puente de ingesta (9) | Aprobadas en sandbox |
| Despliegue Docker / CI | No ejecutado; Dockerfile con comprobación de OpenSSL ≥ 3.5 al compilar |
| Simulación Shor | N = 15 únicamente |
| Revisión independiente, ACVP, hardware edge | No demostrado |

Los SHA-256 de los archivos entregados están en `SHA256SUMS.txt`; verificar con `sha256sum -c SHA256SUMS.txt`. El PDF no puede contener su propio hash.
