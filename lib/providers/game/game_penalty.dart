// lib/providers/game/game_penalty.dart

part of '../game_provider.dart';

mixin _PenaltyLogic on _GameBase {
  bool _isProcessingSquats = false;
  Future<void> _penaltyOpChain = Future<void>.value();

  Future<void> _enqueuePenaltyOp(Future<void> Function() action) {
    _penaltyOpChain =
        _penaltyOpChain.then((_) => action()).catchError((Object e) {
      dlog("Erreur opération pénalité : $e");
    });
    return _penaltyOpChain;
  }

  Future<void> _applyPenaltyStateAsync({
    required bool active,
    required int squatsDone,
    required int squatsGoal,
    required bool persistState,
  }) async {
    final int safeGoal = squatsGoal > 0 ? squatsGoal : 100;
    await StorageService.writePenaltyState(
      active: active,
      squatsDone: squatsDone,
      squatsGoal: safeGoal,
    );

    if (persistState) {
      if (_sandbox && SandboxManager.persistPenalty) {
        await SandboxManager.saveSandbox(_toJson());
      } else if (!_sandbox) {
        await _saveNow();
      }
    }

    if (active) {
      await LockService.lockScreen(force: true);
    } else {
      await LockService.unlockScreen(force: true);
    }
  }

  void restorePenaltyState(int squatsDone, int squatsGoal) {
    _isInPenaltyZone = true;
    _penaltySquatsDone = squatsDone;
    _kPenaltyGoal = squatsGoal > 0 ? squatsGoal : 100;
    unawaited(
      _enqueuePenaltyOp(
        () => _applyPenaltyStateAsync(
          active: true,
          squatsDone: _penaltySquatsDone,
          squatsGoal: _kPenaltyGoal,
          persistState: false,
        ),
      ),
    );
    _notify();
  }

  @override
  void triggerDailyPenalty() {
    if (!_isInPenaltyZone) {
      _isInPenaltyZone = true;
      _penaltySquatsDone = 0;
      _kPenaltyGoal = 100;
    } else {
      _kPenaltyGoal += 100;
    }

    unawaited(
      _enqueuePenaltyOp(
        () => _applyPenaltyStateAsync(
          active: true,
          squatsDone: _penaltySquatsDone,
          squatsGoal: _kPenaltyGoal,
          persistState: true,
        ),
      ),
    );
    _notify();
  }

  void triggerPenaltyState(String reason) {
    dlog("Pénalité déclenchée : $reason");
    triggerDailyPenalty();
  }

  void sandboxTriggerDailyPenalty() {
    _isInPenaltyZone = true;
    _penaltySquatsDone = 0;
    _kPenaltyGoal = 100;

    unawaited(
      _enqueuePenaltyOp(
        () => _applyPenaltyStateAsync(
          active: true,
          squatsDone: 0,
          squatsGoal: 100,
          persistState: true,
        ),
      ),
    );
    NotificationService.showNotification(
      "PÉNALITÉ QUOTIDIENNE",
      "Quête non validée. Le Système verrouille le Hardware.",
      type: 'penalty',
    );
    _notify();
  }

  void triggerDungeonBreakPenalty() {
    _isInPenaltyZone = true;
    _penaltySquatsDone = 0;
    _kPenaltyGoal = 150;

    unawaited(
      _enqueuePenaltyOp(
        () => _applyPenaltyStateAsync(
          active: true,
          squatsDone: _penaltySquatsDone,
          squatsGoal: _kPenaltyGoal,
          persistState: true,
        ),
      ),
    );
    _notify();
  }

  @override
  void processPenaltySquats(int count) {
    if (_isProcessingSquats) return;
    _isProcessingSquats = true;

    try {
      if (!_isInPenaltyZone) {
        _isInPenaltyZone = true;
      }

      _penaltySquatsDone += count;
      dlog(
          "Squats de pénalité : +$count | Total : $_penaltySquatsDone / $_kPenaltyGoal");

      final bool shouldPersist = !(_sandbox && !SandboxManager.persistPenalty);

      if (_penaltySquatsDone >= _kPenaltyGoal) {
        _isInPenaltyZone = false;
        _penaltySquatsDone = 0;
        _kPenaltyGoal = 100;

        unawaited(
          _enqueuePenaltyOp(
            () => _applyPenaltyStateAsync(
              active: false,
              squatsDone: 0,
              squatsGoal: 100,
              persistState: shouldPersist,
            ),
          ),
        );
        _notify();

        NotificationService.showNotification(
          "PÉNALITÉ PURGÉE",
          "Le Système lève le verrouillage. Reprenez votre entraînement.",
          type: 'levelup',
        );
      } else {
        unawaited(
          _enqueuePenaltyOp(
            () => _applyPenaltyStateAsync(
              active: true,
              squatsDone: _penaltySquatsDone,
              squatsGoal: _kPenaltyGoal,
              persistState: shouldPersist,
            ),
          ),
        );
        _notify();
      }
    } catch (e) {
      dlog("Erreur critique processPenaltySquats : $e");
    } finally {
      _isProcessingSquats = false;
    }
  }
}