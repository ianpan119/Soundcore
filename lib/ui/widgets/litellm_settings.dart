import 'package:flutter/material.dart';

import '../../ai/litellm_stt.dart';
import '../../state/recorder_controller.dart';
import '../../theme/app_theme.dart';

/// Settings for an OpenAI-compatible transcription endpoint such as LiteLLM.
class LiteLlmSettingsSection extends StatefulWidget {
  const LiteLlmSettingsSection({super.key, required this.controller});

  final RecorderController controller;

  @override
  State<LiteLlmSettingsSection> createState() => _LiteLlmSettingsSectionState();
}

class _LiteLlmSettingsSectionState extends State<LiteLlmSettingsSection> {
  late final TextEditingController _baseUrl = TextEditingController(
    text: widget.controller.liteLlmBaseUrl ?? '',
  );
  late final TextEditingController _apiKey = TextEditingController(
    text: widget.controller.liteLlmApiKeyStored ?? '',
  );
  late final TextEditingController _model = TextEditingController(
    text:
        widget.controller.liteLlmModel ??
        LiteLlmSttService.suggestedModels.first,
  );
  bool _busy = false;
  String? _message;

  @override
  void dispose() {
    _baseUrl.dispose();
    _apiKey.dispose();
    _model.dispose();
    super.dispose();
  }

  String? _validate() {
    if (LiteLlmSttService.transcriptionUri(_baseUrl.text) == null) {
      return '请输入 https:// 开头的地址，例如 https://example.com/v1';
    }
    if (_apiKey.text.trim().isEmpty) return '请输入 API Key';
    if (_model.text.trim().isEmpty) return '请选择或输入模型';
    return null;
  }

  Future<void> _save({bool clear = false}) async {
    if (_busy) return;
    final invalid = clear ? null : _validate();
    if (invalid != null) {
      setState(() => _message = invalid);
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await widget.controller.saveLiteLlmSettings(
        baseUrl: clear ? '' : _baseUrl.text,
        apiKey: clear ? '' : _apiKey.text,
        model: clear ? '' : _model.text,
      );
      if (clear) {
        _baseUrl.clear();
        _apiKey.clear();
      }
      if (mounted) {
        setState(() => _message = clear ? 'LiteLLM 设置已清除' : 'LiteLLM 设置已保存');
      }
    } catch (_) {
      if (mounted) setState(() => _message = '无法保存，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        key: const ValueKey('litellm-base-url'),
        controller: _baseUrl,
        enabled: !_busy,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(
          labelText: 'LiteLLM 地址',
          hintText: 'https://example.com/v1',
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('litellm-api-key'),
        controller: _apiKey,
        enabled: !_busy,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(labelText: 'LiteLLM API Key'),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('litellm-model'),
        controller: _model,
        enabled: !_busy,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: '模型',
          suffixIcon: PopupMenuButton<String>(
            tooltip: '选择模型',
            icon: const Icon(Icons.arrow_drop_down_rounded),
            enabled: !_busy,
            onSelected: (value) => setState(() => _model.text = value),
            itemBuilder: (context) => [
              for (final model in LiteLlmSttService.suggestedModels)
                PopupMenuItem(value: model, child: Text(model)),
            ],
          ),
        ),
      ),
      const SizedBox(height: 8),
      const Text(
        '录音结束后在录音详情中转写。录音会转成 16 kHz WAV，'
        '超过 10 分钟自动分段上传到 {地址}/audio/transcriptions。',
        style: TextStyle(
          color: AppColors.textSecondary,
          fontSize: 12,
          height: 1.35,
        ),
      ),
      const SizedBox(height: 12),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (widget.controller.liteLlmConfigured)
            TextButton(
              onPressed: _busy ? null : () => _save(clear: true),
              child: const Text('清除'),
            ),
          const SizedBox(width: 8),
          FilledButton(
            key: const ValueKey('litellm-save'),
            onPressed: _busy ? null : _save,
            child: Text(_busy ? '正在保存…' : '保存'),
          ),
        ],
      ),
      if (_message != null) ...[const SizedBox(height: 8), Text(_message!)],
    ],
  );
}
