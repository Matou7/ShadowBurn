// lib/services/cerberus_background_service.dart

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';
import 'lock_service.dart';
import 'storage_service.dart';

@pragma('vm:entry-point')
void cerberusCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      if (task != CerberusBackgroundService.taskName) {
        return true;
      }

      final penaltyState = await StorageService.readPenaltyState();
      final bool isActive = penaltyState['active'] == true;
      if (!isActive) {
        return true;
      }

      await LockService.lockScreen(force: false);
      return true;
    } catch (e, stack) {
      debugPrint('[CERBERUS_BACKGROUND] Échec tâche : $e');
      debugPrintStack(stackTrace: stack);
      return false;
    }
  });
}

class CerberusBackgroundService {
  static const String taskName = 'cerberus_periodic_check';
  static const String _prefsPrevLevelKey = 'cerberus_prev_level';
  static const String _prefsPrevMaxHpKey = 'cerberus_prev_max_hp';

  static bool _isInitialized = false;
  static bool _stateLoaded = false;

  static int previousLevel = 1;
  static int currentLevel = 1;
  static int previousMaxHealth = 100;

  static Future<void> _ensurePersistedStateLoaded() async {
    if (_stateLoaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      previousLevel = prefs.getInt(_prefsPrevLevelKey) ?? 1;
      currentLevel = previousLevel;
      previousMaxHealth = prefs.getInt(_prefsPrevMaxHpKey) ?? 100;
      _stateLoaded = true;
    } catch (e) {
      debugPrint('[CERBERUS_BG] Chargement état persisté impossible : $e');
    }
  }

  static Future<void> _persistState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefsPrevLevelKey, previousLevel);
      await prefs.setInt(_prefsPrevMaxHpKey, previousMaxHealth);
    } catch (e) {
      debugPrint('[CERBERUS_BG] Sauvegarde état persisté impossible : $e');
    }
  }

  static Future<void> initialize() async {
    if (_isInitialized) return;
    await _ensurePersistedStateLoaded();
    await Workmanager().initialize(cerberusCallbackDispatcher);
    _isInitialized = true;
  }

  static Future<void> startPeriodicCheck() async {
    if (!_isInitialized) {
      await initialize();
    }
    await Workmanager().registerPeriodicTask(
      taskName,
      taskName,
      frequency: const Duration(minutes: 15),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  static Future<void> stopPeriodicCheck() async {
    try {
      await Workmanager().cancelByUniqueName(taskName);
    } catch (e) {
      debugPrint('[CERBERUS_BG] Erreur arrêt tâche : $e');
    }
    previousLevel = 1;
    currentLevel = 1;
    previousMaxHealth = 100;
    _stateLoaded = true;
    await _persistState();
  }

  static Future<void> syncHunterState(String hunterId) async {
    if (hunterId.trim().isEmpty) return;
    await _ensurePersistedStateLoaded();

    try {
      final doc = await FirebaseFirestore.instance
          .collection('hunters')
          .doc(hunterId)
          .get();

      if (!doc.exists || doc.data() == null) return;
      final data = doc.data()!;

      final int fetchedLevel =
          (data['level'] as num?)?.toInt() ?? previousLevel;
      final int fetchedMaxHealth =
          (data['maxHealth'] as num?)?.toInt() ?? previousMaxHealth;

      currentLevel = fetchedLevel;

      final bool levelChanged = currentLevel != previousLevel;
      final bool maxHealthChanged = fetchedMaxHealth != previousMaxHealth;

      if (levelChanged || maxHealthChanged) {
        previousLevel = currentLevel;
        previousMaxHealth = fetchedMaxHealth;
        await _persistState();

        await FirebaseFirestore.instance
            .collection('hunters')
            .doc(hunterId)
            .update({
          'lastCerberusSync': FieldValue.serverTimestamp(),
        });
      }
    } catch (e, stack) {
      debugPrint('[CERBERUS_SYNC] Échec synchronisation ($hunterId) : $e');
      debugPrintStack(stackTrace: stack);
    }
  }
}