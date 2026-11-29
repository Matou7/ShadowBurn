// lib/screens/restore_pro_screen.dart

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/game_provider.dart';
import '../services/auth_recovery_service.dart';

class RestoreProScreen extends StatefulWidget {
  const RestoreProScreen({super.key});

  @override
  State<RestoreProScreen> createState() => _RestoreProScreenState();
}

class _RestoreProScreenState extends State<RestoreProScreen> {
  final TextEditingController _cardLast4Controller = TextEditingController();

  String? _googleToken;
  String? _googleEmail;
  bool _isLoading = false;
  String? _statusMessage;
  bool _isSuccess = false;

  Future<void> _handleGoogleSignIn() async {
    setState(() {
      _isLoading = true;
      _googleToken = null;
      _googleEmail = null;
      _statusMessage = "Sélection du compte Google en cours...";
      _isSuccess = false;
    });

    final authRes = await AuthRecoveryService.signInAndGetGoogleToken(
      forceAccountPicker: true,
    );
    if (!mounted) return;

    setState(() {
      _isLoading = false;
      if (authRes.token != null && authRes.token!.isNotEmpty) {
        _googleToken = authRes.token;
        _googleEmail = authRes.email;
        _isSuccess = true;
        _statusMessage =
            "Compte Google connecté : ${authRes.email ?? 'validé'}.";
      } else {
        _isSuccess = false;
        _statusMessage = authRes.error ?? "Échec de la connexion Google.";
      }
    });
  }

  Future<void> _handleVerification() async {
    final String last4 =
        AuthRecoveryService.normalizeDigits4(_cardLast4Controller.text);

    if (last4.length != 4) {
      setState(() {
        _statusMessage =
            "Veuillez entrer exactement les 4 derniers chiffres de la carte.";
        _isSuccess = false;
      });
      return;
    }

    if (_googleToken == null || _googleToken!.trim().isEmpty) {
      setState(() {
        _statusMessage =
            "Connectez d'abord votre compte Google pour vérifier votre identité.";
        _isSuccess = false;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _statusMessage =
          "Vérification Google + 4 derniers chiffres sur Render...";
      _isSuccess = false;
    });

    try {
      final game = Provider.of<GameProvider>(context, listen: false);
      final String hwId = await game.getUniqueHardwareIdForCheckout();

      final FirebaseLicenseRestoreResult result =
          await AuthRecoveryService.restoreLicenseWithGoogleAndRender(
        googleToken: _googleToken!,
        cardLast4: last4,
        hardwareId: hwId,
        optionalLicenseKey: null,
        userName: game.username,
      );

      if (!mounted) return;

      if (result.success &&
          result.licenseKey != null &&
          result.licenseKey!.trim().isNotEmpty) {
        await game.saveLicenseLocally(result.licenseKey!.trim().toUpperCase());
      }

      if (!mounted) return;

      setState(() {
        _isLoading = false;
        _isSuccess = result.success;
        _statusMessage = result.message;
      });

      if (result.success) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("[SYSTÈMES] Pass Pro restauré et activé."),
            backgroundColor: Color(0xFF00FF66),
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 3),
          ),
        );

        Future.delayed(const Duration(seconds: 1), () {
          if (mounted) {
            Navigator.of(context).pop(true);
          }
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _isSuccess = false;
        _statusMessage = "Erreur lors de la restauration : $e";
      });
    }
  }

  @override
  void dispose() {
    _cardLast4Controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool googleReady =
        _googleToken != null && _googleToken!.trim().isNotEmpty;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0B10),
      appBar: AppBar(
        title: const Text(
          "RESTAURATION DU RANG",
          style: TextStyle(letterSpacing: 2, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 12),
            const Center(
              child: Icon(
                Icons.verified_user_outlined,
                size: 68,
                color: Color(0xFF00E5FF),
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              "RESTAURATION PRO (GOOGLE + CARTE)",
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              "Connectez votre compte Google et entrez les 4 derniers chiffres de la carte utilisée lors de l'achat.",
              textAlign: TextAlign.center,
              style:
                  TextStyle(color: Color(0xFFAAAAAA), fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _isLoading ? null : _handleGoogleSignIn,
              icon: Icon(
                googleReady ? Icons.swap_horiz : Icons.account_circle,
                color: googleReady
                    ? const Color(0xFF00FF66)
                    : const Color(0xFF00E5FF),
              ),
              label: Text(
                googleReady
                    ? "GOOGLE LIÉ : ${_googleEmail ?? 'OK'} (CHANGER)"
                    : "1. CONNEXION COMPTE GOOGLE",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: googleReady
                      ? const Color(0xFF00FF66)
                      : const Color(0xFF00E5FF),
                  fontWeight: FontWeight.bold,
                  fontSize: googleReady ? 12 : 14,
                ),
              ),
              style: OutlinedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(vertical: 15, horizontal: 12),
                side: BorderSide(
                  color: googleReady
                      ? const Color(0xFF00FF66)
                      : const Color(0xFF00E5FF),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _cardLast4Controller,
              keyboardType: TextInputType.number,
              maxLength: 4,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
              style: const TextStyle(
                color: Colors.white,
                fontFamily: 'monospace',
                letterSpacing: 4,
                fontSize: 16,
              ),
              decoration: InputDecoration(
                counterText: "",
                filled: true,
                fillColor: const Color(0xFF14141E),
                labelText: "2. 4 derniers chiffres de la carte",
                labelStyle: const TextStyle(color: Colors.white54, fontSize: 12),
                hintText: "4242",
                hintStyle: const TextStyle(color: Colors.white30),
                prefixIcon:
                    const Icon(Icons.credit_card, color: Color(0xFFFF9100)),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFFFF9100)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(
                      color: const Color(0xFFFF9100).withValues(alpha: 0.4)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide:
                      const BorderSide(color: Color(0xFF00FF66), width: 1.5),
                ),
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _isLoading ? null : _handleVerification,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00E5FF),
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              child: _isLoading
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.black),
                    )
                  : const Text(
                      "RESTAURER MON ACCÈS PRO",
                      style: TextStyle(
                          fontWeight: FontWeight.bold, letterSpacing: 1),
                    ),
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 24),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _isSuccess
                      ? const Color(0xFF00FF66).withValues(alpha: 0.1)
                      : Colors.redAccent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _isSuccess
                        ? const Color(0xFF00FF66)
                        : Colors.redAccent,
                  ),
                ),
                child: Text(
                  _statusMessage!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _isSuccess
                        ? const Color(0xFF00FF66)
                        : Colors.redAccent,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}