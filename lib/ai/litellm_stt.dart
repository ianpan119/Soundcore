import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'progress_multipart.dart';
import 'stt_types.dart';

const liteLlmChinesePrompt = '若內容為中文，請以繁體中文（臺灣用語）逐字轉錄；其他語言請保留原文。';

/// Errors from an OpenAI-compatible `/audio/transcriptions` endpoint (for
/// example a self-hosted LiteLLM proxy). Messages never include the API key or
/// the response body.
class LiteLlmSttException implements Exception {
  const LiteLlmSttException(this.code, {this.statusCode});

  final String code;
  final int? statusCode;

  String get message => switch (code) {
    'config' => '请在设置中填写 LiteLLM 地址、API Key 和模型',
    'credentials' => 'LiteLLM API Key 无效或无权使用此模型，请在设置中更新',
    'blocked' => '请求被网关拦截（HTTP 403），请检查网络或访问设置',
    'model' => '找不到此模型，请在设置中检查模型名称',
    'too_large' => '录音片段超过服务上限，请缩短后重试',
    'rate_limit' => 'LiteLLM 请求过多或额度不足，请稍后重试',
    'server' => 'LiteLLM 服务暂时不可用，请稍后重试',
    'network' => '无法连接 LiteLLM，请检查网络后重试',
    'audio' => '无法读取录音，请重新下载',
    'cancelled' => '处理已取消，可重试',
    _ =>
      statusCode == null
          ? 'LiteLLM 转写失败，请重试'
          : 'LiteLLM 转写失败（HTTP $statusCode），请检查设置后重试',
  };

  @override
  String toString() => 'LiteLlmSttException($code, $statusCode)';
}

/// File transcription through an OpenAI-compatible
/// `POST {baseUrl}/audio/transcriptions` endpoint.
///
/// The recording is converted to 16 kHz mono PCM WAV. Recordings longer than
/// [segmentDuration] are uploaded in overlapping segments and the returned
/// texts are joined, because hosted models limit the length (e.g. 15 minutes)
/// or size (e.g. 25 MB) of one upload.
class LiteLlmSttService {
  LiteLlmSttService({
    http.Client? client,
    this.segmentDuration = const Duration(minutes: 10),
    this.segmentOverlap = const Duration(seconds: 2),
    this.requestTimeout = const Duration(minutes: 6),
  }) : assert(segmentOverlap < segmentDuration),
       _client = client ?? http.Client();

  /// Model names offered in Settings; any other name can be typed in.
  static const suggestedModels = [
    'gemini-3.5-transcribe',
    'azure-gpt-transcribe',
  ];

  static const uploadSampleRate = 16000;

  final http.Client _client;
  final Duration segmentDuration;
  final Duration segmentOverlap;
  final Duration requestTimeout;

  String? baseUrl;
  String? apiKey;
  String? model;

  bool get isConfigured =>
      transcriptionUri(baseUrl) != null &&
      (apiKey?.trim().isNotEmpty ?? false) &&
      (model?.trim().isNotEmpty ?? false);

  /// `{base}/audio/transcriptions`, or null when [base] is not an http(s) URL.
  static Uri? transcriptionUri(String? base) {
    var value = base?.trim() ?? '';
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.isEmpty) return null;
    final uri = Uri.tryParse('$value/audio/transcriptions');
    if (uri == null ||
        !(uri.isScheme('https') || uri.isScheme('http')) ||
        uri.host.isEmpty) {
      return null;
    }
    return uri;
  }

  void dispose() => _client.close();

  Future<SttResult> transcribeWav(
    String wavPath, {
    String? language,
    SttFileProgressCallback? onProgress,
    bool Function()? isCurrent,
  }) async {
    final uri = transcriptionUri(baseUrl);
    final key = apiKey?.trim() ?? '';
    final modelName = model?.trim() ?? '';
    if (uri == null || key.isEmpty || modelName.isEmpty) {
      throw const LiteLlmSttException('config');
    }
    onProgress?.call(const SttFileProgress(SttFileStage.preparing));

    final file = File(wavPath);
    final RandomAccessFile input;
    try {
      input = await file.open();
    } on FileSystemException {
      throw const LiteLlmSttException('audio');
    }
    try {
      final info = await _readWavInfo(input, await input.length());
      final segments = segmentFrames(
        info.frames,
        info.sampleRate,
        segment: segmentDuration,
        overlap: segmentOverlap,
      );
      final outputBytes = [
        for (final (start, end) in segments)
          44 +
              2 *
                  resampledLength(
                    end - start,
                    info.sampleRate,
                    uploadSampleRate,
                  ),
      ];
      final totalBytes = outputBytes.fold<int>(0, (sum, n) => sum + n);
      var uploadedBefore = 0;
      final texts = <String>[];
      String? detectedLanguage;
      for (var index = 0; index < segments.length; index++) {
        if (isCurrent != null && !isCurrent()) {
          throw const LiteLlmSttException('cancelled');
        }
        final (start, end) = segments[index];
        await input.setPosition(info.dataOffset + start * info.blockAlign);
        final raw = await input.read((end - start) * info.blockAlign);
        final wav = await _encodeInBackground(
          raw,
          info.channels,
          info.sampleRate,
        );
        if (isCurrent != null && !isCurrent()) {
          throw const LiteLlmSttException('cancelled');
        }
        final base = uploadedBefore;
        final data = await _post(
          uri,
          key: key,
          model: modelName,
          language: language,
          wav: wav,
          filename: 'segment-${(index + 1).toString().padLeft(2, '0')}.wav',
          onSent: (sent, total) {
            onProgress?.call(
              sent >= total && index == segments.length - 1
                  ? const SttFileProgress(SttFileStage.processing)
                  : SttFileProgress(
                      SttFileStage.uploading,
                      uploadedBytes: base + sent,
                      totalBytes: totalBytes,
                    ),
            );
          },
        );
        uploadedBefore += wav.length;
        final text = data['text'];
        if (text is! String) throw const LiteLlmSttException('response');
        texts.add(text);
        final lang = data['language'];
        if (detectedLanguage == null && lang is String && lang.isNotEmpty) {
          detectedLanguage = lang;
        }
      }
      onProgress?.call(const SttFileProgress(SttFileStage.fetching));
      return SttResult(
        text: mergeSegmentTexts(texts),
        durationSec: info.frames / info.sampleRate,
        language: detectedLanguage,
        sourcePath: wavPath,
      );
    } finally {
      await input.close();
    }
  }

  Future<Map<String, dynamic>> _post(
    Uri uri, {
    required String key,
    required String model,
    required String? language,
    required Uint8List wav,
    required String filename,
    required void Function(int sent, int total) onSent,
  }) async {
    final request = http.MultipartRequest('POST', uri)
      ..headers['Authorization'] = 'Bearer $key'
      ..headers['Accept'] = 'application/json'
      ..fields['model'] = model
      ..fields['response_format'] = 'json';
    final lang = language?.trim();
    final hasExplicitLanguage =
        lang != null && lang.isNotEmpty && lang != 'auto';
    if (hasExplicitLanguage) {
      request.fields['language'] = lang;
    }
    if (!hasExplicitLanguage || lang.toLowerCase().startsWith('zh')) {
      request.fields['prompt'] = liteLlmChinesePrompt;
    }
    request.files.add(
      multipartFileWithProgress(
        field: 'file',
        bytes: wav,
        filename: filename,
        onProgress: onSent,
      ),
    );
    final http.Response response;
    try {
      final streamed = await _client.send(request).timeout(requestTimeout);
      response = await http.Response.fromStream(
        streamed,
      ).timeout(requestTimeout);
    } on TimeoutException {
      throw const LiteLlmSttException('network');
    } on SocketException {
      throw const LiteLlmSttException('network');
    } on HandshakeException {
      throw const LiteLlmSttException('network');
    } on http.ClientException {
      throw const LiteLlmSttException('network');
    }
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      final contentType = response.headers['content-type'] ?? '';
      throw LiteLlmSttException(switch (status) {
        401 => 'credentials',
        403 when contentType.contains('text/html') => 'blocked',
        403 => 'credentials',
        404 => 'model',
        413 => 'too_large',
        429 => 'rate_limit',
        >= 500 => 'server',
        _ => 'response',
      }, statusCode: status);
    }
    try {
      final value = jsonDecode(utf8.decode(response.bodyBytes));
      if (value is Map<String, dynamic>) return value;
    } on FormatException {
      // Do not expose response bodies.
    }
    throw LiteLlmSttException('response', statusCode: status);
  }

  /// Splits [totalFrames] into `(start, end)` frame ranges no longer than
  /// [segment] that overlap by [overlap]. A short tail (under 1/20 of a
  /// segment) is folded into the previous range instead of being sent alone.
  static List<(int, int)> segmentFrames(
    int totalFrames,
    int sampleRate, {
    required Duration segment,
    required Duration overlap,
  }) {
    if (totalFrames <= 0) return const [];
    final length = math.max(
      1,
      (sampleRate * segment.inMicroseconds / 1e6).round(),
    );
    final shared = (sampleRate * overlap.inMicroseconds / 1e6).round();
    final step = math.max(1, length - shared);
    final tail = length ~/ 20;
    final ranges = <(int, int)>[];
    for (var start = 0; ; start += step) {
      var end = math.min(start + length, totalFrames);
      if (totalFrames - end <= tail) end = totalFrames;
      ranges.add((start, end));
      if (end >= totalFrames) break;
    }
    return ranges;
  }

  /// Number of samples produced when resampling [frames] from [from] to [to].
  static int resampledLength(int frames, int from, int to) =>
      from == to ? frames : (frames * to) ~/ from;

  /// Joins segment transcripts, dropping text repeated across the overlap.
  static String mergeSegmentTexts(List<String> parts) {
    var merged = '';
    for (final part in parts) {
      var text = part.trim();
      if (text.isEmpty) continue;
      if (merged.isEmpty) {
        merged = text;
        continue;
      }
      final shared = _overlapLength(merged, text);
      text = text.substring(shared).trim();
      if (text.isEmpty) continue;
      merged = '$merged\n$text';
    }
    return merged;
  }

  static int _overlapLength(String previous, String next) {
    const minimum = 4;
    final limit = math.min(80, math.min(previous.length, next.length));
    for (var length = limit; length >= minimum; length--) {
      if (previous.endsWith(next.substring(0, length))) return length;
    }
    return 0;
  }
}

class _WavInfo {
  const _WavInfo({
    required this.dataOffset,
    required this.dataLength,
    required this.sampleRate,
    required this.channels,
  });

  final int dataOffset;
  final int dataLength;
  final int sampleRate;
  final int channels;

  int get blockAlign => channels * 2;
  int get frames => dataLength ~/ blockAlign;
}

Future<_WavInfo> _readWavInfo(RandomAccessFile input, int fileLength) async {
  await input.setPosition(0);
  final head = await input.read(math.min(fileLength, 1 << 16));
  if (head.length < 12 ||
      String.fromCharCodes(head, 0, 4) != 'RIFF' ||
      String.fromCharCodes(head, 8, 12) != 'WAVE') {
    throw const LiteLlmSttException('audio');
  }
  final bytes = ByteData.sublistView(head);
  int? format;
  int? channels;
  int? sampleRate;
  int? bits;
  var position = 12;
  while (position + 8 <= head.length) {
    final id = String.fromCharCodes(head, position, position + 4);
    final size = bytes.getUint32(position + 4, Endian.little);
    final body = position + 8;
    if (id == 'fmt ' && body + 16 <= head.length) {
      format = bytes.getUint16(body, Endian.little);
      channels = bytes.getUint16(body + 2, Endian.little);
      sampleRate = bytes.getUint32(body + 4, Endian.little);
      bits = bytes.getUint16(body + 14, Endian.little);
    } else if (id == 'data') {
      if ((format != 1 && format != 0xFFFE) ||
          bits != 16 ||
          channels == null ||
          channels < 1 ||
          sampleRate == null ||
          sampleRate < 8000) {
        throw const LiteLlmSttException('audio');
      }
      final available = fileLength - body;
      final length = size == 0 || size > available ? available : size;
      final info = _WavInfo(
        dataOffset: body,
        dataLength: length,
        sampleRate: sampleRate,
        channels: channels,
      );
      if (info.frames == 0) throw const LiteLlmSttException('audio');
      return info;
    }
    position = body + size + (size.isOdd ? 1 : 0);
  }
  throw const LiteLlmSttException('audio');
}

// Top-level so the isolate closure only captures sendable values.
Future<Uint8List> _encodeInBackground(Uint8List raw, int channels, int rate) =>
    Isolate.run(
      () => encodeMono16kWav(raw, channels: channels, sampleRate: rate),
    );

/// Converts interleaved little-endian PCM16 to a 16 kHz mono PCM16 WAV file.
///
/// Channels are averaged. Higher sample rates are low-pass filtered
/// (windowed sinc) before decimation to avoid aliasing.
Uint8List encodeMono16kWav(
  Uint8List pcm, {
  required int channels,
  required int sampleRate,
}) {
  const target = LiteLlmSttService.uploadSampleRate;
  final source = ByteData.sublistView(pcm);
  final frames = pcm.length ~/ (channels * 2);
  final mono = Float64List(frames);
  for (var i = 0; i < frames; i++) {
    var sum = 0;
    for (var c = 0; c < channels; c++) {
      sum += source.getInt16((i * channels + c) * 2, Endian.little);
    }
    mono[i] = sum / channels;
  }

  final outLength = LiteLlmSttService.resampledLength(
    frames,
    sampleRate,
    target,
  );
  final out = ByteData(44 + outLength * 2);
  _writeWavHeader(out, outLength * 2, target);

  final ratio = sampleRate / target;
  final filter = sampleRate > target ? _lowPass(sampleRate, target) : null;
  final half = filter == null ? 0 : filter.length ~/ 2;
  double sampleAt(int index) {
    if (filter == null) return mono[index.clamp(0, frames - 1)];
    var acc = 0.0;
    for (var j = 0; j < filter.length; j++) {
      acc += filter[j] * mono[(index + j - half).clamp(0, frames - 1)];
    }
    return acc;
  }

  for (var k = 0; k < outLength; k++) {
    final position = sampleRate == target ? k.toDouble() : k * ratio;
    final i0 = position.floor();
    final fraction = position - i0;
    var value = sampleAt(i0);
    if (fraction > 1e-9) {
      value = value * (1 - fraction) + sampleAt(i0 + 1) * fraction;
    }
    out.setInt16(
      44 + k * 2,
      value.round().clamp(-32768, 32767).toInt(),
      Endian.little,
    );
  }
  return out.buffer.asUint8List();
}

Float64List _lowPass(int sampleRate, int target) {
  final ratio = (sampleRate / target).ceil();
  final taps = 16 * ratio + 1;
  final cutoff = 0.45 * target / sampleRate;
  final center = taps ~/ 2;
  final h = Float64List(taps);
  var sum = 0.0;
  for (var n = 0; n < taps; n++) {
    final m = n - center;
    final sinc = m == 0
        ? 2 * cutoff
        : math.sin(2 * math.pi * cutoff * m) / (math.pi * m);
    final window = 0.54 - 0.46 * math.cos(2 * math.pi * n / (taps - 1));
    h[n] = sinc * window;
    sum += h[n];
  }
  for (var n = 0; n < taps; n++) {
    h[n] /= sum;
  }
  return h;
}

void _writeWavHeader(ByteData header, int dataLength, int sampleRate) {
  void ascii(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      header.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  header.setUint32(4, 36 + dataLength, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, 1, Endian.little);
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, sampleRate * 2, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  header.setUint32(40, dataLength, Endian.little);
}
