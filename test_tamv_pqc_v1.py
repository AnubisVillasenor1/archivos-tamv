
import copy, random, base64, pytest
import tamv_pqc_ref as p

@pytest.fixture(scope="module")
def feds():
    return {k: p.Federation(k) for k in ("F1","F3","F5")}

def _err(f):
    try: f(); return None
    except Exception as e: return str(e)

def test_roundtrip(feds):
    e = p.seal(feds["F3"], feds["F1"], b"hola", 1)
    assert p.open_env(feds["F3"], feds["F1"], e, 0) == b"hola"

def test_nonce_and_kem_fresh(feds):
    a = p.seal(feds["F3"], feds["F1"], b"x", 1); b = p.seal(feds["F3"], feds["F1"], b"x", 2)
    assert a["nonce"] != b["nonce"] and a["kem_ciphertext"] != b["kem_ciphertext"]
    assert a["ciphertext_aes256gcm"] != b["ciphertext_aes256gcm"]

@pytest.mark.parametrize("field", ["version","src_fed","dst_fed","counter","kem_alg","sig_alg",
    "ephemeral_pub_x25519","kem_ciphertext","nonce","ciphertext_aes256gcm"])
def test_any_header_or_body_tamper_rejected(feds, field):
    e = p.seal(feds["F3"], feds["F1"], b"datos", 5)
    t = copy.deepcopy(e)
    t[field] = (t[field] + 1) if isinstance(t[field], int) else ("Z" + t[field][1:] if t[field][0] != "Z" else "Y" + t[field][1:])
    assert _err(lambda: p.open_env(feds["F3"], feds["F1"], t, 0)) is not None

def test_random_bitflips_in_ciphertext_never_open(feds):
    e = p.seal(feds["F3"], feds["F1"], b"datos", 7)
    raw = bytearray(p._u(e["ciphertext_aes256gcm"])); rnd = random.Random(2026)
    for _ in range(25):
        t = copy.deepcopy(e); r = bytearray(raw); r[rnd.randrange(len(r))] ^= 1 << rnd.randrange(8)
        t["ciphertext_aes256gcm"] = p._b(bytes(r))
        assert _err(lambda: p.open_env(feds["F3"], feds["F1"], t, 0)) is not None

def test_dual_signature_fail_closed(feds):
    e = p.seal(feds["F3"], feds["F1"], b"d", 1)
    a = copy.deepcopy(e); a["sig_mldsa65"] = p._b(b"\x00" * 3309)
    b = copy.deepcopy(e); b["sig_ed25519"] = p._b(b"\x00" * 64)
    assert _err(lambda: p.open_env(feds["F3"], feds["F1"], a, 0)) == "FAIL_CLOSED:ML-DSA"
    assert _err(lambda: p.open_env(feds["F3"], feds["F1"], b, 0)) == "FAIL_CLOSED:ED25519"

def test_replay_and_order(feds):
    e = p.seal(feds["F3"], feds["F1"], b"d", 3)
    assert _err(lambda: p.open_env(feds["F3"], feds["F1"], e, 3)) == "FAIL_CLOSED:REPLAY"
    assert _err(lambda: p.open_env(feds["F3"], feds["F1"], e, 9)) == "FAIL_CLOSED:REPLAY"

def test_wrong_sender_or_receiver(feds):
    e = p.seal(feds["F3"], feds["F1"], b"d", 1)
    assert _err(lambda: p.open_env(feds["F5"], feds["F1"], e, 0)) is not None   # remitente equivocado
    assert _err(lambda: p.open_env(feds["F3"], feds["F5"], e, 0)) is not None   # receptor equivocado

def test_sizes_match_fips(feds):
    e = p.seal(feds["F3"], feds["F1"], b"d", 1)
    assert len(p._u(e["kem_ciphertext"])) == 1088      # ML-KEM-768 (FIPS 203)
    assert len(p._u(e["sig_mldsa65"])) == 3309         # ML-DSA-65 (FIPS 204)
    assert len(p._u(e["ephemeral_pub_x25519"])) == 32
