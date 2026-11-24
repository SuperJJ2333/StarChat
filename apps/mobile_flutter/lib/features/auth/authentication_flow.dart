import 'package:flutter/cupertino.dart';
import '../../core/business_api_client.dart';
import 'login_page.dart';
import 'registration_controller.dart';
import 'registration_page.dart';
import 'verification_page.dart';

enum _AuthPage { login, register, verify }

final class AuthenticationFlow extends StatefulWidget {
  const AuthenticationFlow(
      {super.key,
      required this.api,
      required this.onLogin,
      this.onPhoneLogin,
      this.onPhoneInvitationContinue,
      this.onConfirmMatrixAccountSwitch,
      this.onCancelMatrixAccountSwitch,
      this.onConfirmNewDeviceRecovery,
      this.onCancelNewDeviceRecovery,
      required this.onAuthenticated});
  final BusinessApiClient api;
  final Future<void> Function(String, String,
      {String invitationCode,
      bool termsAccepted,
      bool Function()? shouldContinue})? onPhoneLogin;
  final Future<void> Function(String, String, String,
      {bool termsAccepted,
      bool Function()? shouldContinue})? onPhoneInvitationContinue;
  final Future<void> Function(String, String) onLogin;
  final Future<void> Function()? onConfirmMatrixAccountSwitch;
  final Future<void> Function()? onCancelMatrixAccountSwitch;
  final Future<void> Function()? onConfirmNewDeviceRecovery;
  final Future<void> Function()? onCancelNewDeviceRecovery;
  final Future<void> Function() onAuthenticated;
  @override
  State<AuthenticationFlow> createState() => _AuthenticationFlowState();
}

final class _AuthenticationFlowState extends State<AuthenticationFlow> {
  late final RegistrationController registration =
      RegistrationController(gateway: widget.api);
  String? initialPhone;
  _AuthPage page = _AuthPage.login;
  @override
  void dispose() {
    registration.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (page) {
        _AuthPage.login => LoginPage(
            api: widget.api,
            onLogin: widget.onLogin,
            onPhoneLogin: widget.onPhoneLogin,
            onPhoneInvitationContinue: widget.onPhoneInvitationContinue,
            onConfirmMatrixAccountSwitch: widget.onConfirmMatrixAccountSwitch,
            onCancelMatrixAccountSwitch: widget.onCancelMatrixAccountSwitch,
            onConfirmNewDeviceRecovery: widget.onConfirmNewDeviceRecovery,
            onCancelNewDeviceRecovery: widget.onCancelNewDeviceRecovery,
            onAuthenticated: widget.onAuthenticated,
            onPhoneRegistrationRequired: (phone) => setState(() {
              initialPhone = phone;
              page = _AuthPage.register;
            }),
            onRegister: () => setState(() {
              initialPhone = null;
              page = _AuthPage.register;
            })),
        _AuthPage.register => RegistrationPage(
            controller: registration,
            initialPhone: initialPhone,
            onVerification: (_) => setState(() => page = _AuthPage.verify),
            onBack: () => setState(() => page = _AuthPage.login)),
        _AuthPage.verify => VerificationPage(
            controller: registration,
            onCompleted: () => setState(() => page = _AuthPage.login))
      };
}
