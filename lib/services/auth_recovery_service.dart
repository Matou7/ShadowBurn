// lib/services/auth_recovery_service.dart

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

class FirebaseLicenseRestoreResult {
  final bool success;
  final String? licenseKey;
  final String message;

  const FirebaseLicenseRestoreResult({
    required this.success,
    this.licenseKey,
    required this.message,
  });
}

class AuthRecoveryService {
  static const List<String> _cardLast4CandidateFields = <String>[
    'card_last4',
    'cardLast4',
    'last4',
    'card_last_4',
    'payment_last4',
    'stripe_last4',
  ];

  static String normalizeDigits4(String raw) {
    final digitsOnly = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digitsOnly.length >= 4) {
      return digitsOnly.substring(digitsOnly.length - 4);
    }
    return digitsOnly;
  }

  static String _extractCardLast4FromDoc(Map<String, dynamic> data) {
    for (final field in _cardLast4CandidateFields) {
      final dynamic val = data[field];
      if (val != null) {
        final normalized = normalizeDigits4(val.toString().trim());
        if (normalized.length == 4) {
          return normalized;
        }
      }
    }
    return '';
  }

  /// Restaure et lie une licence Pro existante directement via Cloud Firestore,
  /// en vérifiant les 4 derniers chiffres de la carte enregistrés sur la licence.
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
      final docRef = colRef.doc(cleanKey);

      final DocumentSnapshot> initialSnap =
          await docRef.get().timeout(const Duration(seconds: 7));

      if (!initialSnap.exists || initialSnap.data() == null) {
        return const FirebaseLicenseRestoreResult(
          success: false,
          message: "Licence introuvable dans Firebase.",
        );
      }

      final Map<String, dynamic> initialData = initialSnap.data()!;
      if (initialData['revoked'] == true || initialData['active'] == false) {
        return const FirebaseLicenseRestoreResult(
          success: false,
          message: "Cette licence est révoquée ou inactive.",
        );
      }

      final String storedLast4 = _extractCardLast4FromDoc(initialData);
      if (storedLast4.isEmpty) {
        return const FirebaseLicenseRestoreResult(
          success: false,
          message:
              "Aucun numéro de carte (4 derniers chiffres) n'est associé à cette licence dans Firebase.",
        );
      }

      if (storedLast4 != cleanLast4) {
        return const FirebaseLicenseRestoreResult(
          success: false,
          message:
              "Les 4 derniers chiffres de la carte ne correspondent pas à cette licence.",
        );
      }

      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final DocumentSnapshot> txSnap =
            await transaction.get(docRef);
        if (!txSnap.exists || txSnap.data() == null) {
          throw StateError("Licence introuvable.");
        }

        final Map<String, dynamic> txData = txSnap.data()!;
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
          'active': true,
          'revoked': false,
          'hardware_id': cleanHw,
          'used_by': cleanHw,
          'restored_at_ms': nowMs,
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
      debugPrint("[FIREBASE_RESTORE] ${e.code}: ${e.message}");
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
