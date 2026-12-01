// lib/providers/game_provider.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:vibration/vibration.dart';

import '../core/balance.dart';
import '../core/json_utils.dart';
import '../core/log.dart';
import '../core/titles.dart';
import '../models/dungeon.dart';
import '../services/audio_service.dart';
import '../services/auth_recovery_service.dart';
import '../services/lock_service.dart';
import '../services/notification_service.dart';
import '../services/sandbox_manager.dart';
import '../services/step_service.dart';
import '../services/storage_service.dart';
import 'urgent_quest_provider.dart';

part 'game/game_state.dart';
part 'game/game_lifecycle.dart';
part 'game/game_save.dart';
part 'game/game_day.dart';
part 'game/game_dungeons.dart';
part 'game/game_penalty.dart';
part 'game/game_admin.dart';
part 'game/game_xp.dart';
part 'game/game_legacy.dart';

class GameProvider extends _GameBase
    with
        WidgetsBindingObserver,
        _LifecycleLogic,
        _SaveLogic,
        _DayLogic,
        _DungeonLogic,
        _PenaltyLogic,
        _AdminLogic,
        _XpLogic,
        _LegacyUiCompat {
  static const String _kPersistentHardwareIdPref = 'shadow_persistent_hw_id_v1';
  static const String _kLastKnownLicenseKeyPref =
      'shadow_last_known_license_key_v1';

  String _persistedLicenseKey = '';
  String _lastKnownLicenseKey = '';
  String _awakeningDate = '';
  String? _pairedAdminRoom;
  String? _pairedAdminKey;
  Future<void>? _licenseInitFuture;
  bool _hasPurgedRaidsThisSession = false;

  StreamSubscription<DocumentSnapshot>? _licenseDocSub;
  String _watchedLicenseKey = '';

  String get licenseKey => _persistedLicenseKey;
  String get monitoredLicenseKey => _persistedLicenseKey.isNotEmpty
      ? _persistedLicenseKey
      : _lastKnownLicenseKey;
  String get awakeningDate =>
      _awakeningDate.isNotEmpty ? _awakeningDate : '--/--/----';
  String? get pairedAdminRoom => _pairedAdminRoom;
  String? get pairedAdminKey => _pairedAdminKey;
  bool get isAdminPaired =>
      _pairedAdminRoom != null && _pairedAdminRoom!.trim().isNotEmpty;

  String get shortLicenseKey {
    if (_persistedLicenseKey.isEmpty) return '';
    final clean = _persistedLicenseKey.trim().toUpperCase();
    if (clean.contains('-')) {
      final parts = clean.split('-');
      if (parts.length >= 2) {
        return "${parts[parts.length - 2]}-${parts[parts.length - 1]}";
      }
    }
    return clean.length > 9 ? clean.substring(clean.length - 9) : clean;
  }

  GameProvider() {
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initPreferencesAndState());
  }

  Future<void> _initPreferencesAndState() async {
    _licenseInitFuture = _restoreCachedLicense();
    await Future.wait([
      _restorePairedAdminRoom(),
      _initAwakeningDate(),
    ]);
    await initializeGame();
  }

  Future<bool> ensureProStatusLoaded() async {
    if (_isPro && _persistedLicenseKey.isNotEmpty) return true;
    if (_licenseInitFuture != null) {
      await _licenseInitFuture;
    } else {
      await _restoreCachedLicense();
    }
    return _isPro && _persistedLicenseKey.isNotEmpty;
  }

  Future<void> _restorePairedAdminRoom() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final room = prefs.getString('shadow_paired_admin_room');
      final key = prefs.getString('shadow_paired_admin_key');
      if (room != null && room.trim().isNotEmpty) {
        _pairedAdminRoom = room.trim();
        _pairedAdminKey = (key ?? '').trim();
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> pairAdminRoom(String roomId, {String adminKey = ''}) async {
    final cleanRoom = roomId.trim();
    if (cleanRoom.isEmpty) return;
    _pairedAdminRoom = cleanRoom;
    _pairedAdminKey = adminKey.trim();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('shadow_paired_admin_room', _pairedAdminRoom!);
      await prefs.setString('shadow_paired_admin_key', _pairedAdminKey ?? '');
    } catch (_) {}
  }

  Future<void> unpairAdminRoom() async {
    _pairedAdminRoom = null;
    _pairedAdminKey = null;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('shadow_paired_admin_room');
      await prefs.remove('shadow_paired_admin_key');
    } catch (_) {}
  }

  Future<void> _initAwakeningDate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? savedDate = prefs.getString('shadow_awakening_date');

      if (savedDate == null || savedDate.trim().isEmpty) {
        final now = DateTime.now();
        savedDate =
            "${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}";
        await prefs.setString('shadow_awakening_date', savedDate);
      }

      _awakeningDate = savedDate;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _restoreCachedLicense() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('shadow_user_license_key');
      final lastKnown = prefs.getString(_kLastKnownLicenseKeyPref);
      if (lastKnown != null && lastKnown.trim().isNotEmpty) {
        _lastKnownLicenseKey = lastKnown.trim().toUpperCase();
      }
      if (saved != null && saved.trim().isNotEmpty) {
        final cleanKey = saved.trim().toUpperCase();
        _persistedLicenseKey = cleanKey;
        _lastKnownLicenseKey = cleanKey;
        _isPro = true;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> revokeProStatusLocally({bool clearKnownKey = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('shadow_user_license_key');
      if (clearKnownKey) {
        await prefs.remove(_kLastKnownLicenseKeyPref);
        _lastKnownLicenseKey = '';
      } else if (_persistedLicenseKey.isNotEmpty) {
        _lastKnownLicenseKey = _persistedLicenseKey;
        await prefs.setString(_kLastKnownLicenseKeyPref, _lastKnownLicenseKey);
      }
      final bool wasPro = _isPro || _persistedLicenseKey.isNotEmpty;
      _persistedLicenseKey = '';
      _isPro = false;
      if (wasPro) {
        notifyListeners();
        debugPrint(
            "[MONARCH SYSTEM] Rétrogradation vers le plan Free : Licence invalide ou révoquée.");
      }
    } catch (_) {}
  }

  Future<void> saveLicenseLocally(String key, {bool startWatch = true}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final clean = key.trim().toUpperCase();
      if (clean.isEmpty) return;
      await prefs.setString('shadow_user_license_key', clean);
      await prefs.setString(_kLastKnownLicenseKeyPref, clean);
      final bool changed = !_isPro || _persistedLicenseKey != clean;
      _persistedLicenseKey = clean;
      _lastKnownLicenseKey = clean;
      _isPro = true;
      if (changed) {
        notifyListeners();
      }
      if (startWatch) {
        unawaited(startLicenseRealtimeWatch());
      }
    } catch (_) {}
  }

  Future<void> applyRemoteLicenseSnapshot(
    DocumentSnapshot doc,
    String currentHwId, {
    String fallbackKey = '',
  }) async {
    final Object? rawData = doc.data();
    if (!doc.exists || rawData == null || rawData is! Map) {
      await revokeProStatusLocally(clearKnownKey: true);
      return;
    }

    final Map<String, dynamic> data = Map<String, dynamic>.from(rawData);
    if (data['revoked'] == true || data['active'] == false) {
      await revokeProStatusLocally(clearKnownKey: false);
      return;
    }

    final String serverHwId = (data['hardware_id'] ?? '').toString().trim();
    final String serverUsedBy = (data['used_by'] ?? '').toString().trim();

    if (currentHwId.trim().isNotEmpty &&
        currentHwId != 'UNKNOWN_HARDWARE_ID') {
      if (serverHwId.isNotEmpty && serverHwId != currentHwId) {
        await revokeProStatusLocally(clearKnownKey: false);
        return;
      }
      if (serverUsedBy.isNotEmpty && serverUsedBy != currentHwId) {
        await revokeProStatusLocally(clearKnownKey: false);
        return;
      }
    }

    final String resolvedKey =
        (data['key']?.toString().trim().isNotEmpty == true)
            ? data['key'].toString().trim().toUpperCase()
            : (doc.id.trim().isNotEmpty
                ? doc.id.trim().toUpperCase()
                : fallbackKey.trim().toUpperCase());

    if (resolvedKey.isNotEmpty) {
      await saveLicenseLocally(resolvedKey, startWatch: false);
    }
  }

  Future<void> startLicenseRealtimeWatch() async {
    final String hwId = await getUniqueHardwareIdForCheckout();
    final String keyToWatch = monitoredLicenseKey.trim().toUpperCase();

    if (keyToWatch.isEmpty) return;
    if (_licenseDocSub != null && _watchedLicenseKey == keyToWatch) return;

    await _licenseDocSub?.cancel();
    _watchedLicenseKey = keyToWatch;
    _licenseDocSub = FirebaseFirestore.instance
        .collection('pro_licenses')
        .doc(keyToWatch)
        .snapshots()
        .listen(
      (docSnap) {
        unawaited(applyRemoteLicenseSnapshot(
          docSnap,
          hwId,
          fallbackKey: keyToWatch,
        ));
      },
      onError: (Object e) {
        debugPrint("[LICENSE REALTIME DOC] $e");
      },
    );
  }

  String _generateRandomInstallToken(String prefix) {
    final rng = Random.secure();
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final partA =
        List.generate(8, (_) => chars[rng.nextInt(chars.length)]).join();
    final partB =
        List.generate(8, (_) => chars[rng.nextInt(chars.length)]).join();
    return "${prefix}_${partA}_$partB";
  }

  @override
  Future<String> getUniqueHardwareIdForCheckout() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final String? existing = prefs.getString(_kPersistentHardwareIdPref);
      if (existing != null && existing.trim().isNotEmpty) {
        return existing.trim();
      }

      final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
      String prefix = "DEV";
      if (kIsWeb) {
        final webInfo = await deviceInfo.webBrowserInfo;
        final rawTag =
            (webInfo.vendor ?? 'WEB').replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
        prefix =
            "WEB_${rawTag.isEmpty ? 'BROWSER' : rawTag.substring(0, min(8, rawTag.length))}";
      } else if (Platform.isAndroid) {
        final androidInfo = await deviceInfo.androidInfo;
        final rawModel =
            androidInfo.model.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
        prefix =
            "AND_${rawModel.isEmpty ? 'DEVICE' : rawModel.substring(0, min(10, rawModel.length))}";
      } else if (Platform.isIOS) {
        final iosInfo = await deviceInfo.iosInfo;
        final rawSys =
            iosInfo.systemName.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
        prefix =
            "IOS_${rawSys.isEmpty ? 'DEVICE' : rawSys.substring(0, min(8, rawSys.length))}";
      }

      final String created = _generateRandomInstallToken(prefix.toUpperCase());
      await prefs.setString(_kPersistentHardwareIdPref, created);
      return created;
    } catch (_) {
      return "UNKNOWN_HARDWARE_ID";
    }
  }

  @override
  Future<bool> requestHardwareAutoRecovery({
    bool silent = false,
    String? email,
    String? proof,
  }) async {
    try {
      final String candidateLast4 =
          AuthRecoveryService.normalizeDigits4(proof ?? '');
      if (candidateLast4.length != 4) {
        return false;
      }

      final authRes = await AuthRecoveryService.signInAndGetGoogleToken(
        forceAccountPicker: true,
      );
      if (authRes.token == null || authRes.token!.trim().isEmpty) {
        return false;
      }

      final String hwId = await getUniqueHardwareIdForCheckout();
      final FirebaseLicenseRestoreResult res =
          await AuthRecoveryService.restoreLicenseWithGoogleAndRender(
        googleToken: authRes.token!,
        cardLast4: candidateLast4,
        hardwareId: hwId,
        optionalLicenseKey:
            (email != null && email.trim().isNotEmpty) ? email.trim() : null,
        userName: _username,
      );

      if (res.success &&
          res.licenseKey != null &&
          res.licenseKey!.trim().isNotEmpty) {
        await saveLicenseLocally(res.licenseKey!.trim().toUpperCase());
        await _forceSaveRealDisk();
        return true;
      }
    } catch (e) {
      debugPrint("[GOOGLE_AUTO_RECOVERY] Erreur : $e");
    }
    return false;
  }

  Future<bool> _verifyLicenseWithBackend(
    String cleanKey, {
    bool allowOfflineCache = false,
    bool bindOnServer = false,
  }) async {
    final String hwId = await getUniqueHardwareIdForCheckout();
    if (cleanKey.trim().isEmpty ||
        hwId.trim().isEmpty ||
        hwId == 'UNKNOWN_HARDWARE_ID') {
      return allowOfflineCache;
    }

    try {
      final colRef = FirebaseFirestore.instance.collection('pro_licenses');
      final targetDocRef = colRef.doc(cleanKey);

      if (!bindOnServer) {
        final snap =
            await targetDocRef.get().timeout(const Duration(seconds: 6));
        final Object? rawSnap = snap.data();
        if (!snap.exists || rawSnap == null || rawSnap is! Map) {
          return false;
        }
        final Map<String, dynamic> data = Map<String, dynamic>.from(rawSnap);

        if (data['revoked'] == true || data['active'] == false) {
          return false;
        }

        final String boundHw = (data['hardware_id'] ?? '').toString().trim();
        final String boundUsedBy = (data['used_by'] ?? '').toString().trim();
        if (boundHw.isNotEmpty && boundHw != hwId) {
          return false;
        }
        if (boundUsedBy.isNotEmpty && boundUsedBy != hwId) {
          return false;
        }
        return true;
      }

      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final snapshot = await transaction.get(targetDocRef);
        final Object? rawSnap = snapshot.data();
        if (!snapshot.exists || rawSnap == null || rawSnap is! Map) {
          throw StateError('Licence introuvable.');
        }

        final Map<String, dynamic> data = Map<String, dynamic>.from(rawSnap);

        if (data['revoked'] == true || data['active'] == false) {
          throw StateError('Licence révoquée ou inactive.');
        }

        final String boundHw = (data['hardware_id'] ?? '').toString().trim();
        final String boundUsedBy = (data['used_by'] ?? '').toString().trim();

        if (boundHw.isNotEmpty && boundHw != hwId) {
          throw StateError('Licence déjà liée à un autre hardware_id.');
        }
        if (boundUsedBy.isNotEmpty && boundUsedBy != hwId) {
          throw StateError('Licence déjà liée à un autre used_by.');
        }

        final int nowMs = DateTime.now().millisecondsSinceEpoch;
        transaction.update(targetDocRef, {
          'used': true,
          'hardware_id': hwId,
          'used_by': hwId,
          'user_name': _username,
          'used_at': data['used_at'] ?? FieldValue.serverTimestamp(),
          'activated_at_ms': data['activated_at_ms'] ?? nowMs,
          'last_verified_ms': nowMs,
        });
      }).timeout(const Duration(seconds: 8));

      return true;
    } on TimeoutException {
      return allowOfflineCache;
    } on FirebaseException catch (e) {
      debugPrint('[PRO VALIDATION] Firebase ${e.code}: ${e.message}');
      if (allowOfflineCache &&
          (e.code == 'unavailable' ||
              e.code == 'network-request-failed' ||
              e.code == 'deadline-exceeded')) {
        return true;
      }
      return false;
    } on StateError catch (e) {
      debugPrint('[PRO VALIDATION] Refus : ${e.message}');
      return false;
    } catch (_) {
      return allowOfflineCache;
    }
  }

  @override
  Future<bool> activateProKey(String rawKey) async {
    final String cleanKey = rawKey.trim().toUpperCase();
    if (cleanKey.isEmpty || cleanKey.length < 4) return false;

    if (cleanKey == "FREE" || cleanKey == "RESET-PRO") {
      await revokeProStatusLocally(clearKnownKey: true);
      return false;
    }

    final bool isVerified = await _verifyLicenseWithBackend(
      cleanKey,
      allowOfflineCache: false,
      bindOnServer: true,
    );
    if (isVerified) {
      await saveLicenseLocally(cleanKey);
      await _forceSaveRealDisk();
      return true;
    }
    return false;
  }

  @override
  Future<void> showOtpRecoveryDialog(BuildContext context) async {
    bool isLoading = false;
    String feedback = "";
    String? googleToken;
    String? googleEmail;
    final cardLast4Controller = TextEditingController();

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            final bool googleReady =
                googleToken != null && googleToken!.trim().isNotEmpty;

            return AlertDialog(
              backgroundColor: const Color(0xFF121217),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFF00E5FF), width: 1.5),
              ),
              title: const Row(
                children: [
                  Icon(Icons.verified_user, color: Color(0xFF00E5FF)),
                  SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      "RESTAURATION GOOGLE + CARTE",
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      "Connectez votre compte Google et entrez les 4 derniers chiffres de la carte (sans clé obligatoire).",
                      style: TextStyle(
                          color: Colors.white70, fontSize: 12, height: 1.4),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: isLoading
                          ? null
                          : () async {
                              setDialogState(() {
                                isLoading = true;
                                googleToken = null;
                                googleEmail = null;
                                feedback = "Sélection du compte Google...";
                              });
                              final authRes = await AuthRecoveryService
                                  .signInAndGetGoogleToken(
                                forceAccountPicker: true,
                              );
                              if (!dialogCtx.mounted) return;
                              setDialogState(() {
                                isLoading = false;
                                if (authRes.token != null &&
                                    authRes.token!.isNotEmpty) {
                                  googleToken = authRes.token;
                                  googleEmail = authRes.email;
                                  feedback =
                                      "SUCCÈS : Compte ${authRes.email ?? 'Google'} lié.";
                                } else {
                                  feedback = authRes.error ??
                                      "REFUSÉ : Connexion Google annulée.";
                                }
                              });
                            },
                      icon: Icon(
                        googleReady
                            ? Icons.swap_horiz
                            : Icons.account_circle,
                        color: googleReady
                            ? const Color(0xFF00FF66)
                            : const Color(0xFF00E5FF),
                      ),
                      label: Text(
                        googleReady
                            ? "${googleEmail ?? 'GOOGLE LIÉ'} (CHANGER)"
                            : "CONNEXION GOOGLE",
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: cardLast4Controller,
                      keyboardType: TextInputType.number,
                      maxLength: 4,
                      inputFormatters: <TextInputFormatter>[
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: const InputDecoration(
                        counterText: "",
                        labelText: "4 derniers chiffres de la carte",
                        labelStyle:
                            TextStyle(color: Colors.white38, fontSize: 11),
                        enabledBorder: UnderlineInputBorder(
                            borderSide: BorderSide(color: Color(0xFF00E5FF))),
                        focusedBorder: UnderlineInputBorder(
                            borderSide: BorderSide(color: Color(0xFF00FF66))),
                      ),
                    ),
                    if (feedback.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        feedback,
                        style: TextStyle(
                          color: feedback.contains("SUCCÈS")
                              ? Colors.greenAccent
                              : Colors.redAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isLoading ? null : () => Navigator.pop(ctx),
                  child: const Text("ANNULER",
                      style: TextStyle(color: Colors.white54)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00E5FF),
                    foregroundColor: Colors.black,
                  ),
                  onPressed: isLoading
                      ? null
                      : () async {
                          final last4 = AuthRecoveryService.normalizeDigits4(
                              cardLast4Controller.text);
                          if (!googleReady) {
                            setDialogState(() {
                              feedback =
                                  "REFUSÉ : Connectez d'abord votre compte Google.";
                            });
                            return;
                          }
                          if (last4.length != 4) {
                            setDialogState(() {
                              feedback =
                                  "REFUSÉ : Entrez les 4 derniers chiffres.";
                            });
                            return;
                          }

                          setDialogState(() {
                            isLoading = true;
                            feedback = "Vérification Render...";
                          });

                          final hwId = await getUniqueHardwareIdForCheckout();
                          final res = await AuthRecoveryService
                              .restoreLicenseWithGoogleAndRender(
                            googleToken: googleToken!,
                            cardLast4: last4,
                            hardwareId: hwId,
                            userName: _username,
                          );

                          if (res.success &&
                              res.licenseKey != null &&
                              res.licenseKey!.trim().isNotEmpty) {
                            await saveLicenseLocally(
                                res.licenseKey!.trim().toUpperCase());
                            await _forceSaveRealDisk();
                          }

                          if (!dialogCtx.mounted) return;
                          setDialogState(() {
                            isLoading = false;
                            if (res.success) {
                              feedback =
                                  "SUCCÈS : Licence vérifiée et activée !";
                              Future.delayed(const Duration(seconds: 1), () {
                                if (dialogCtx.mounted &&
                                    Navigator.canPop(dialogCtx)) {
                                  Navigator.pop(dialogCtx);
                                }
                              });
                            } else {
                              feedback = "REFUSÉ : ${res.message}";
                            }
                          });
                        },
                  child: isLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.black),
                        )
                      : const Text("RESTAURER"),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> purgeExpiredRaids({bool force = false}) async {
    if (!force && _hasPurgedRaidsThisSession) return;
    _hasPurgedRaidsThisSession = true;

    try {
      final firestore = FirebaseFirestore.instance;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      const int staleThresholdMs = 30 * 60 * 1000;
      const int finishedGraceMs = 5 * 60 * 1000;

      final snapshot = await firestore.collection('current_raids').get();
      for (var doc in snapshot.docs) {
        final data = doc.data();
        final String status =
            (data['status'] as String? ?? 'waiting').toLowerCase();

        int lastSignalMs = (data['last_activity_ms'] as num?)?.toInt() ?? 0;
        if (lastSignalMs == 0) {
          final dynamic rawLastSeen = data['arena_last_seen'];
          if (rawLastSeen is Timestamp) {
            lastSignalMs = rawLastSeen.millisecondsSinceEpoch;
          } else if (rawLastSeen is int) {
            lastSignalMs = rawLastSeen;
          }
        }

        bool shouldDelete = false;
        if (['finished', 'abandoned', 'closed'].contains(status)) {
          shouldDelete =
              lastSignalMs > 0 && (nowMs - lastSignalMs) > finishedGraceMs;
        } else if (['victory', 'failed'].contains(status)) {
          shouldDelete =
              lastSignalMs > 0 && (nowMs - lastSignalMs) > staleThresholdMs;
        } else if (lastSignalMs > 0 &&
            (nowMs - lastSignalMs) > staleThresholdMs) {
          shouldDelete = true;
        }

        if (shouldDelete) {
          await doc.reference.delete();
        }
      }
    } catch (e) {
      dlog("[NETTOYAGE RAID] Erreur : $e");
    }
  }

  @override
  void setUrgentQuestProvider(UrgentQuestProvider p) {
    _urgent = p;
    _urgent!.onTimeExpired = () {
      triggerPenaltyState("Échec de la Quête Urgente.");
    };
    _urgent!.onChanged = () {
      persistGame();
    };
    _urgent!.onQuestSuccess = (double xp, int gold) {
      addXp(xp);
      _coins += gold;
      persistGame();
    };
  }

  @override
  void dispose() {
    _licenseDocSub?.cancel();
    _clockTimer?.cancel();
    _dungeonTimer?.cancel();
    _saveTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}