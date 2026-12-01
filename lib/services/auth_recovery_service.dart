// lib/services/auth_recovery_service.dart

import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

class FirebaseLicenseRestoreResult {
  final bool success;
  final String? licenseKey;
  final String? googleEmail;
  final String message;

  const FirebaseLicenseRestoreResult({
    required this.success,
    this.licenseKey,
    this.googleEmail,
    required this.message,
  });
}

class AuthRecoveryService {
  static const String _restoreRenderUrl =
      "https://shadowburn-webhook.onrender.com/api/restore-pro-google";

  static const String _googleWebClientId =
      "1045603092576-klojvprpfmnoikv1aiikauiccfms7m19.apps.googleusercontent.com";

  static String normalizeDigits4(String raw) {
    final digitsOnly = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digitsOnly.length >= 4) {
      return digitsOnly.substring(digitsOnly.length - 4);
    }
    return digitsOnly;
  }

  static String _extractCardLast4FromDoc(Map<String, dynamic> data) {
    final dynamic val = data['card_last4'];
    if (val == null) return '';
    final normalized = normalizeDigits4(val.toString().trim());
    return normalized.length == 4 ? normalized : '';
  }

  static String _formatGoogleSignInError(Object error) {
    final String raw = error.toString();
    if (raw.contains('sign_in_failed') &&
        (raw.contains(': 10:') || raw.contains('10,'))) {
      return "Erreur config Google Sign-In (code 10) : vérifiez le SHA-1, le plugin google-services et google-services.json.";
    }
    return "Erreur lors de la connexion Google : $raw";
  }

  static Future<({String? token, String? email, String? error})>
      signInAndGetGoogleToken({bool forceAccountPicker = true}) async {
    try {
      final GoogleSignIn signIn = GoogleSignIn(
        serverClientId: _googleWebClientId,
        scopes: ['email', 'profile'],
      );

      if (forceAccountPicker) {
        try {
          await signIn.signOut();
        } catch (_) {}
        try {
          await signIn.disconnect();
        } catch (_) {}
        try {
          await FirebaseAuth.instance.signOut();
        } catch (_) {}
      }

      final GoogleSignInAccount? account = await signIn.signIn();
      if (account == null) {
        return (
          token: null,
          email: null,
          error: "Connexion Google annulée.",
        );
      }

      final GoogleSignInAuthentication googleAuth =
          await account.authentication;
      String? tokenToSend = googleAuth.idToken;

      try {
        if (googleAuth.accessToken != null || googleAuth.idToken != null) {
          final credential = GoogleAuthProvider.credential(
            accessToken: googleAuth.accessToken,
            idToken: googleAuth.idToken,
          );
          final userCred =
              await FirebaseAuth.instance.signInWithCredential(credential);
          final String? fbIdToken = await userCred.user?.getIdToken(true);
          if (fbIdToken != null && fbIdToken.isNotEmpty) {
            tokenToSend = fbIdToken;
          }
        }
      } catch (e) {
        debugPrint("[GOOGLE_FIREBASE_AUTH_WARN] $e");
      }

      if (tokenToSend == null || tokenToSend.trim().isEmpty) {
        return (
          token: null,
          email: account.email,
          error:
              "Impossible d'obtenir le token Google (vérifiez la configuration OAuth / SHA-1 dans Firebase).",
        );
      }

      return (
        token: tokenToSend,
        email: account.email.trim().toLowerCase(),
        error: null,
      );
    } catch (e) {
      debugPrint("[GOOGLE_SIGN_IN_ERROR] $e");
      return (
        token: null,
        email: null,
        error: _formatGoogleSignInError(e),
      );
    }
  }

  static Future<FirebaseLicenseRestoreResult> restoreLicenseWithGoogleAndRender({
    required String googleToken,
    required String cardLast4,
    required String hardwareId,
    String? optionalLicenseKey,
    String userName = '',
  }) async {
    final String cleanToken = googleToken.trim();
    final String cleanLast4 = normalizeDigits4(cardLast4);
    final String cleanHw = hardwareId.trim();
    final String cleanKey = (optionalLicenseKey ?? '').trim().toUpperCase();

    if (cleanToken.isEmpty) {
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Authentification Google requise.",
      );
    }

    if (cleanLast4.length != 4) {
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Entrez exactement les 4 derniers chiffres de la carte.",
      );
    }

    if (cleanHw.isEmpty || cleanHw == 'UNKNOWN_HARDWARE_ID') {
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Identifiant d'appareil indisponible.",
      );
    }

    try {
      final response = await http
          .post(
            Uri.parse(_restoreRenderUrl),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({
              "google_token": cleanToken,
              "card_last4": cleanLast4,
              "hardware_id": cleanHw,
              "license_key": cleanKey.isEmpty ? null : cleanKey,
              "user_name": userName.trim(),
            }),
          )
          .timeout(const Duration(seconds: 25));

      if (response.statusCode == 200) {
        final Map<String, dynamic> body =
            jsonDecode(response.body) as Map<String, dynamic>;
        final String returnedKey =
            (body['key'] ?? cleanKey).toString().trim().toUpperCase();
        return FirebaseLicenseRestoreResult(
          success: true,
          licenseKey: returnedKey.isNotEmpty ? returnedKey : null,
          message: (body['message'] ?? "Licence Pro restaurée via Render.")
              .toString(),
        );
      }

      String detailMsg = "Restauration refusée par le serveur Render.";
      try {
        final Map<String, dynamic> errBody =
            jsonDecode(response.body) as Map<String, dynamic>;
        if (errBody['detail'] != null) {
          detailMsg = errBody['detail'].toString();
        }
      } catch (_) {}

      return FirebaseLicenseRestoreResult(
        success: false,
        message: detailMsg,
      );
    } catch (e) {
      debugPrint("[RENDER_RESTORE_FALLBACK] $e");
      if (cleanKey.isNotEmpty) {
        return restoreLicenseFromFirebase(
          licenseKey: cleanKey,
          cardLast4: cleanLast4,
          hardwareId: cleanHw,
          userName: userName,
        );
      }
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Serveur Render indisponible ou injoignable.",
      );
    }
  }

  static Future<FirebaseLicenseRestoreResult> restoreLicenseFromFirebase({
    required String licenseKey,
    required String cardLast4,
    required String hardwareId,
    String userName = '',
  }) async {
    final String cleanKey = licenseKey.trim().toUpperCase();
    final String cleanLast4 = normalizeDigits4(cardLast4);
    final String cleanHw = hardwareId.trim();

    if (cleanKey.isEmpty || cleanKey.length < 4) {
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Clé Pro invalide ou manquante.",
      );
    }

    if (cleanLast4.length != 4) {
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Entrez les 4 derniers chiffres de la carte.",
      );
    }

    if (cleanHw.isEmpty || cleanHw == 'UNKNOWN_HARDWARE_ID') {
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Identifiant d'appareil indisponible.",
      );
    }

    try {
      final colRef = FirebaseFirestore.instance.collection('pro_licenses');
      var docRef = colRef.doc(cleanKey);

      var initialSnap = await docRef.get().timeout(const Duration(seconds: 7));

      if (!initialSnap.exists || initialSnap.data() == null) {
        final querySnap = await colRef
            .where('key', isEqualTo: cleanKey)
            .limit(1)
            .get()
            .timeout(const Duration(seconds: 7));
        if (querySnap.docs.isEmpty) {
          return const FirebaseLicenseRestoreResult(
            success: false,
            message: "Licence introuvable dans Firebase.",
          );
        }
        docRef = querySnap.docs.first.reference;
        initialSnap = await docRef.get().timeout(const Duration(seconds: 7));
        if (!initialSnap.exists || initialSnap.data() == null) {
          return const FirebaseLicenseRestoreResult(
            success: false,
            message: "Licence introuvable dans Firebase.",
          );
        }
      }

      final Map<String, dynamic> initialData =
          Map<String, dynamic>.from(initialSnap.data()!);
      if (initialData['revoked'] == true || initialData['active'] == false) {
        return const FirebaseLicenseRestoreResult(
          success: false,
          message: "Cette licence est révoquée ou inactive.",
        );
      }

      final String storedLast4 = _extractCardLast4FromDoc(initialData);
      if (storedLast4.isEmpty || storedLast4 != cleanLast4) {
        return const FirebaseLicenseRestoreResult(
          success: false,
          message:
              "Les 4 derniers chiffres de la carte ne correspondent pas.",
        );
      }

      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final txSnap = await transaction.get(docRef);
        if (!txSnap.exists || txSnap.data() == null) {
          throw StateError("Licence introuvable.");
        }

        final Map<String, dynamic> txData =
            Map<String, dynamic>.from(txSnap.data()!);
        if (txData['revoked'] == true || txData['active'] == false) {
          throw StateError("Licence révoquée ou inactive.");
        }

        final String txStoredLast4 = _extractCardLast4FromDoc(txData);
        if (txStoredLast4.isEmpty || txStoredLast4 != cleanLast4) {
          throw StateError("Vérification des 4 derniers chiffres refusée.");
        }

        final int nowMs = DateTime.now().millisecondsSinceEpoch;
        final Map<String, dynamic> updates = <String, dynamic>{
          'used': true,
          'hardware_id': cleanHw,
          'used_by': cleanHw,
          'last_verified_ms': nowMs,
          'used_at': txData['used_at'] ?? FieldValue.serverTimestamp(),
          'activated_at_ms': txData['activated_at_ms'] ?? nowMs,
        };

        if (userName.trim().isNotEmpty) {
          updates['user_name'] = userName.trim();
        }

        transaction.update(docRef, updates);
      }).timeout(const Duration(seconds: 8));

      final String resolvedKey =
          (initialData['key']?.toString().trim().isNotEmpty == true)
              ? initialData['key'].toString().trim().toUpperCase()
              : cleanKey;

      return FirebaseLicenseRestoreResult(
        success: true,
        licenseKey: resolvedKey,
        message: "Licence Pro restaurée et liée à cet appareil.",
      );
    } on TimeoutException {
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Délai dépassé lors de la connexion à Firebase.",
      );
    } on FirebaseException catch (e) {
      debugPrint("[FIREBASE_RESTORE] ${e.code}:${e.message}");
      return FirebaseLicenseRestoreResult(
        success: false,
        message: "Erreur Firebase (${e.code}). Vérifiez votre connexion.",
      );
    } on StateError catch (e) {
      return FirebaseLicenseRestoreResult(
        success: false,
        message: e.message.toString(),
      );
    } catch (e) {
      debugPrint("[FIREBASE_RESTORE_EXCEPTION] $e");
      return const FirebaseLicenseRestoreResult(
        success: false,
        message: "Impossible de restaurer la licence pour le moment.",
      );
    }
  }
}