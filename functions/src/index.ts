import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";
import { onCall } from "firebase-functions/v2/https";
import { issueDeviceSession } from "./session.js";

initializeApp();

/**
 * Called by lib/services/device_session.dart. Next to the database in
 * asia-south1. Creating custom tokens needs the functions' service account to
 * have the Service Account Token Creator role (KEYS.md, "Deploying").
 */
export const startDeviceSession = onCall({ region: "asia-south1" }, (request) =>
  issueDeviceSession(getFirestore(), getAuth(), request.auth?.uid, request.data),
);
