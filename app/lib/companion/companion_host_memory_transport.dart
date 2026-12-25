// Full-mode model rounds use the selected Host provider through one owned
// HTTP attempt. The phone caller owns tools and the durable usage receipt.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

import 'companion_agent_loop.dart';
import 'companion_light.dart';
import 'companion_memory_worker.dart';

class CompanionHostMemoryTransport implements CompanionAgentModelTransport {
  const CompanionHostMemoryTransport({required this.client, required this.capability, this.isCurrent});

  final DshClient client;
  final CompanionAuxiliaryCapability capability;
  final bool Function()? isCurrent;

  @override
  String get provider => capability.provider;

  @override
  String get model => capability.model;

  @override
  bool get configured => capability.supported;

  @override
  bool get agentConfigured => capability.supported && capability.agentSupported;

  @override
  bool get current => isCurrent?.call() ?? true;

  @override
  Future<CompanionAgentMessage?> readAgent({
    required CompanionAgentModelRequest request,
    required String system,
    required List<Map<String, Object?>> messages,
    required List<CompanionAgentTool> tools,
    required bool Function() isCurrent,
    required void Function(String) onText,
    void Function(String)? onThinking,
    required void Function() onDispatchUncertain,
    required void Function() onSent,
    required void Function(Map<String, Object?>) onUsage,
    void Function(Map<String, Object?>, {required bool partial})? onUsageSettled,
    int maxTokens = 800,
  }) => request.readHost(
    client: client,
    capability: capability,
    system: system,
    messages: messages,
    tools: tools,
    isCurrent: () => current && isCurrent(),
    onText: onText,
    onDispatchUncertain: () {
      if (!current || !isCurrent()) throw const DshClosedException('Companion Host route changed');
      onDispatchUncertain();
    },
    onSent: onSent,
    onUsage: onUsage,
    onUsageSettled: onUsageSettled,
    maxTokens: maxTokens,
  );

  @override
  Future<CompanionAuxiliaryReply> call({
    required String requestId,
    required String category,
    required String system,
    required String input,
    required int maxTokens,
    required Future<void> cancelled,
    required void Function() onDispatchUncertain,
    required void Function() onSent,
    required void Function(Map<String, Object?>) onUsage,
  }) async {
    final abort = DshHttpAbort();
    unawaited(cancelled.then((_) => abort.abort()));
    try {
      if (!current) throw const DshClosedException('Companion Host route changed');
      final result = await client.callCompanionAuxiliary(
        capability,
        requestId: requestId,
        kind: category == 'organize' ? 'consolidate' : category,
        system: system,
        input: input,
        maxTokens: maxTokens,
        abort: abort,
        onDispatchUncertain: () {
          if (!current) throw const DshClosedException('Companion Host route changed');
          onDispatchUncertain();
        },
        onSent: onSent,
        onUsage: onUsage,
      );
      if (!current) throw const DshClosedException('Companion Host route changed');
      if (!result.complete) {
        throw CompanionAuxiliaryError(
          problem: _hostProblem(result.errorCode, result.httpStatus),
          notSent: result.dispatched == false,
          terminal: result.terminal,
          code: result.errorCode,
          httpStatus: result.httpStatus,
        );
      }
      // A complete refusal, truncation or empty answer belongs to the common
      // finite invalid-proposal path. Unknown dispatch does not block content.
      return CompanionAuxiliaryReply(text: result.text, terminal: result.terminal, complete: result.complete);
    } on CompanionAuxiliaryFailure catch (error) {
      throw CompanionAuxiliaryError(
        problem: _hostProblem(error.code, error.httpStatus),
        notSent: error.notSent,
        terminal: error.terminal,
        code: error.code,
        httpStatus: error.httpStatus,
      );
    } finally {
      abort.abort();
    }
  }
}

CompanionAuxiliaryProblem _hostProblem(String? code, int? status) {
  // Discovery and a started round must agree which Host failures are about the selected model.
  final host = companionHostFailure(code);
  if (host == CompanionHostFailure.modelUnavailable) return CompanionAuxiliaryProblem.route;
  if (host == CompanionHostFailure.unavailable) return CompanionAuxiliaryProblem.request;
  return switch (code) {
    'invalid-request' || 'request-limit' || 'UNSUPPORTED_REASONING_EFFORT' || 'QUOTA' || 'ACCOUNT_QUOTA' ||
    'INVALID_REQUEST' => CompanionAuxiliaryProblem.request,
    'INVALID_CREDENTIAL' || 'MISSING_CREDENTIAL' || 'SIWC_SIGN_IN_REQUIRED' || 'AUTH' || 'NO_ADAPTER' ||
    'MODEL_UNSUPPORTED' => CompanionAuxiliaryProblem.route,
    // An unqualified 403/404 can describe the request (a missing receipt, for
    // example). Don't diagnose a missing model without a more specific reason.
    _ => CompanionAuxiliaryProblem.fromStatus(status),
  };
}
