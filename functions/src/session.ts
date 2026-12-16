import { createHash, timingSafeEqual } from "node:crypto";
import type { Auth } from "firebase-admin/auth";
import type { Firestore } from "firebase-admin/firestore";
import { HttpsError } from "firebase-functions/v2/https";

/**
 * A session for one phone (KEYS.md, "Cutting a removed phone off").
 *
 * Every phone signs in as the same account, so firestore.rules can't tell them
 * apart. A phone sends its device id and a proof that only the current vault
 * key can make; this checks the proof against the vault record's
 * `sessionCheck` (its SHA-256) and that the device record isn't marked
 * removed, then returns a custom token carrying the device id. The phone signs
 * in with it, and the rules let only sessions of phones still on the list read
 * or write the vault's contents.
 *
 * A removal writes a new `sessionCheck` with the new key in the same
 * transaction that marks the phone removed, so the removed phone, which only
 * has the old key, gets no new session under any id, and its current session
 * stops working at once because its record is removed.
 */
export async function issueDeviceSession(
  db: Firestore,
  auth: Auth,
  uid: string | undefined,
  data: unknown,
): Promise<{ token: string }> {
  if (!uid) throw new HttpsError("unauthenticated", "Sign in first.");
  const { deviceId, proof } = parse(data);
  const vault = db.collection("vaults").doc(uid);
  const device = vault.collection("devices").doc(deviceId);

  await db.runTransaction(async (tx) => {
    const [vaultSnap, deviceSnap] = await tx.getAll(vault, device);
    if (!vaultSnap.exists) throw new HttpsError("failed-precondition", "No vault on this account yet.");
    if (deviceSnap.exists && deviceSnap.get("removed") === true) {
      throw new HttpsError("permission-denied", "This phone was removed from the account.");
    }
    const hash = createHash("sha256").update(proof).digest();
    const check = bytes(vaultSnap.get("sessionCheck"));
    if (check === null) {
      // A vault made before sessions existed: the first phone to ask sets the
      // check. Known limit, KEYS.md.
      tx.update(vault, { sessionCheck: hash });
      return;
    }
    if (check.length !== hash.length || !timingSafeEqual(check, hash)) {
      throw new HttpsError("permission-denied", "This phone doesn't hold the current vault key.");
    }
  });

  return { token: await auth.createCustomToken(uid, { device: deviceId }) };
}

const deviceIdPattern = /^[0-9a-f]{32}$/;
const proofPattern = /^[A-Za-z0-9+/]{43}=$/; // 32 bytes in base64

function parse(data: unknown): { deviceId: string; proof: Buffer } {
  const { deviceId, proof } = (data ?? {}) as Record<string, unknown>;
  if (typeof deviceId !== "string" || !deviceIdPattern.test(deviceId)) {
    throw new HttpsError("invalid-argument", "deviceId must be 32 hex characters.");
  }
  if (typeof proof !== "string" || !proofPattern.test(proof)) {
    throw new HttpsError("invalid-argument", "proof must be 32 bytes in base64.");
  }
  return { deviceId, proof: Buffer.from(proof, "base64") };
}

/** A Firestore bytes field as a Buffer, or null when it's missing or not bytes. */
function bytes(value: unknown): Buffer | null {
  if (value instanceof Uint8Array) return Buffer.from(value);
  if (value && typeof (value as { toUint8Array?: unknown }).toUint8Array === "function") {
    return Buffer.from((value as { toUint8Array: () => Uint8Array }).toUint8Array());
  }
  return null;
}
