import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:anker_recorder/ai/litellm_stt.dart';
import 'package:anker_recorder/ai/stt_types.dart';
import 'package:anker_recorder/state/app_settings_store.dart';
import 'package:anker_recorder/state/recorder_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// All audio here is synthetic and every HTTP call goes to a MockClient.
const _base = 'https://llm.example.test/v1';
const _key = 'test-key-not-real';

Uint8List _wav({
  required int sampleRate,
  required int channels,
  required int frames,
  int Function(int frame, int channel)? sample,
}) {
  final dataLength = frames * channels * 2;
  final data = ByteData(44 + dataLength);
  void ascii(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      data.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + dataLength, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, channels, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * channels * 2, Endian.little);
  data.setUint16(32, channels * 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, dataLength, Endian.little);
  final value =
      sample ??
      ((frame, _) =>
          (math.sin(2 * math.pi * 440 * frame / sampleRate) * 8000).round());
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < channels; c++) {
      data.setInt16(44 + (i * channels + c) * 2, value(i, c), Endian.little);
    }
  }
  return data.buffer.asUint8List();
}

class _Upload {
  _Upload(this.request);

  final http.Request request;
  final fields = <String, String>{};
  late final Uint8List file;
  late final String filename;

  int get wavSampleRate =>
      ByteData.sublistView(file).getUint32(24, Endian.little);
  int get wavChannels =>
      ByteData.sublistView(file).getUint16(22, Endian.little);
  int get wavDataLength =>
      ByteData.sublistView(file).getUint32(40, Endian.little);
}

_Upload _parse(http.Request request) {
  final upload = _Upload(request);
  final type = request.headers['content-type']!;
  final boundary = RegExp(r'boundary=(.+)$').firstMatch(type)!.group(1)!;
  // latin1 maps every byte to one code unit, so binary parts round-trip.
  final body = latin1.decode(request.bodyBytes);
  for (final part in body.split('--$boundary')) {
    final split = part.indexOf('\r\n\r\n');
    if (split < 0) continue;
    final head = part.substring(0, split);
    final content = part.substring(split + 4, part.length - 2);
    final name = RegExp(r'name="([^"]+)"').firstMatch(head)!.group(1)!;
    final filename = RegExp(r'filename="([^"]+)"').firstMatch(head);
    if (filename != null) {
      upload.filename = filename.group(1)!;
      upload.file = Uint8List.fromList(latin1.encode(content));
    } else {
      upload.fields[name] = utf8.decode(latin1.encode(content));
    }
  }
  return upload;
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<String> _writeWav(Uint8List bytes) async {
  final directory = await Directory.systemTemp.createTemp('litellm-stt-');
  addTearDown(() => directory.delete(recursive: true));
  final file = File('${directory.path}/301.wav');
  await file.writeAsBytes(bytes);
  return file.path;
}

LiteLlmSttService _service(
  MockClientHandler handler, {
  Duration segment = const Duration(minutes: 10),
  Duration overlap = const Duration(seconds: 2),
}) {
  final service =
      LiteLlmSttService(
          client: MockClient(handler),
          segmentDuration: segment,
          segmentOverlap: overlap,
        )
        ..baseUrl = '$_base/'
        ..apiKey = _key
        ..model = 'gemini-3.5-transcribe';
  addTearDown(service.dispose);
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('uploads one 16 kHz mono WAV with model, json and bearer key', () async {
    final path = await _writeWav(
      _wav(sampleRate: 48000, channels: 1, frames: 48000 * 3),
    );
    final uploads = <_Upload>[];
    final service = _service((request) async {
      uploads.add(_parse(request));
      return _json({'text': '你好，世界'});
    });
    final stages = <SttFileStage>[];
    final result = await service.transcribeWav(
      path,
      language: 'zh',
      onProgress: (progress) => stages.add(progress.stage),
    );

    expect(result.text, '你好，世界');
    expect(result.durationSec, closeTo(3.0, 0.001));
    expect(uploads, hasLength(1));
    final upload = uploads.single;
    expect(upload.request.method, 'POST');
    expect(upload.request.url.toString(), '$_base/audio/transcriptions');
    expect(upload.request.headers['Authorization'], 'Bearer $_key');
    expect(upload.fields, {
      'model': 'gemini-3.5-transcribe',
      'response_format': 'json',
      'language': 'zh',
      'prompt': '若內容為中文，請以繁體中文（臺灣用語）逐字轉錄；其他語言請保留原文。',
    });
    expect(upload.filename, 'segment-01.wav');
    expect(String.fromCharCodes(upload.file, 0, 4), 'RIFF');
    expect(upload.wavSampleRate, 16000);
    expect(upload.wavChannels, 1);
    expect(upload.wavDataLength, 16000 * 3 * 2);
    expect(upload.file.length, 44 + 16000 * 3 * 2);
    expect(stages.first, SttFileStage.preparing);
    expect(stages, contains(SttFileStage.uploading));
    expect(stages, contains(SttFileStage.processing));
    expect(stages.last, SttFileStage.fetching);
  });

  for (final (language, sentLanguage, expectsPrompt)
      in <(String?, String?, bool)>[
        (null, null, true),
        (' ', null, true),
        ('auto', null, true),
        (' ZH-TW ', 'ZH-TW', true),
        ('en', 'en', false),
      ]) {
    test(
      'sets multipart prompt and language for ${jsonEncode(language)}',
      () async {
        final path = await _writeWav(
          _wav(sampleRate: 16000, channels: 1, frames: 1600),
        );
        final uploads = <_Upload>[];
        final service = _service((request) async {
          uploads.add(_parse(request));
          return _json({'text': 'transcript'});
        });

        await service.transcribeWav(path, language: language);

        final upload = uploads.single;
        expect(upload.fields, {
          'model': 'gemini-3.5-transcribe',
          'response_format': 'json',
          'language': ?sentLanguage,
          if (expectsPrompt) 'prompt': '若內容為中文，請以繁體中文（臺灣用語）逐字轉錄；其他語言請保留原文。',
        });
        expect(upload.filename, 'segment-01.wav');
      },
    );
  }

  test('splits long audio into overlapping segments and merges text', () async {
    final path = await _writeWav(
      _wav(sampleRate: 16000, channels: 1, frames: 16000 * 10),
    );
    final replies = ['第一段的结尾ABCD', 'ABCD第二段内容WXYZ', 'WXYZ第三段'];
    final uploads = <_Upload>[];
    final service = _service(
      (request) async {
        final upload = _parse(request);
        uploads.add(upload);
        return _json({'text': replies[uploads.length - 1]});
      },
      segment: const Duration(seconds: 4),
      overlap: const Duration(seconds: 1),
    );
    final result = await service.transcribeWav(path, language: 'auto');

    expect(uploads.map((upload) => upload.filename), [
      'segment-01.wav',
      'segment-02.wav',
      'segment-03.wav',
    ]);
    for (final upload in uploads) {
      expect(upload.fields.containsKey('language'), isFalse);
      expect(upload.wavSampleRate, 16000);
      expect(upload.wavDataLength, 16000 * 4 * 2);
    }
    expect(result.text, '第一段的结尾ABCD\n第二段内容WXYZ\n第三段');
    expect(result.durationSec, closeTo(10.0, 0.001));
  });

  test('segments respect the 10 minute window and the 25 MB upload limit', () {
    const rate = 16000;
    final single = LiteLlmSttService.segmentFrames(
      rate * 610,
      rate,
      segment: const Duration(minutes: 10),
      overlap: const Duration(seconds: 2),
    );
    expect(single, [(0, rate * 610)]);

    final total = rate * 60 * 25;
    final ranges = LiteLlmSttService.segmentFrames(
      total,
      rate,
      segment: const Duration(minutes: 10),
      overlap: const Duration(seconds: 2),
    );
    expect(ranges.first.$1, 0);
    expect(ranges.last.$2, total);
    for (var i = 0; i < ranges.length; i++) {
      final (start, end) = ranges[i];
      expect(end - start, lessThanOrEqualTo(rate * 630));
      expect(44 + 2 * (end - start), lessThan(25 * 1024 * 1024));
      if (i > 0) expect(ranges[i - 1].$2 - start, rate * 2);
    }
    expect(
      LiteLlmSttService.segmentFrames(
        0,
        rate,
        segment: const Duration(minutes: 1),
        overlap: Duration.zero,
      ),
      isEmpty,
    );
  });

  test('maps HTTP failures without leaking the key or response body', () async {
    final path = await _writeWav(
      _wav(sampleRate: 16000, channels: 1, frames: 1600),
    );
    final cases = <(int, String, String)>[
      (401, 'application/json', 'credentials'),
      (403, 'text/html; charset=UTF-8', 'blocked'),
      (403, 'application/json', 'credentials'),
      (404, 'application/json', 'model'),
      (413, 'application/json', 'too_large'),
      (429, 'application/json', 'rate_limit'),
      (502, 'application/json', 'server'),
      (400, 'application/json', 'response'),
    ];
    for (final (status, type, code) in cases) {
      final service = _service(
        (_) async => http.Response(
          'BODY-MARKER $_key',
          status,
          headers: {'content-type': type},
        ),
      );
      await expectLater(
        service.transcribeWav(path),
        throwsA(
          isA<LiteLlmSttException>()
              .having((e) => e.code, 'code', code)
              .having((e) => e.statusCode, 'status', status)
              .having((e) => e.message, 'message', isNot(contains(_key)))
              .having(
                (e) => e.message,
                'message',
                isNot(contains('BODY-MARKER')),
              )
              .having((e) => '$e', 'toString', isNot(contains(_key))),
        ),
      );
    }

    final offline = _service((_) async => throw http.ClientException('down'));
    await expectLater(
      offline.transcribeWav(path),
      throwsA(
        isA<LiteLlmSttException>().having((e) => e.code, 'code', 'network'),
      ),
    );

    final notJson = _service((_) async => http.Response('<html>', 200));
    await expectLater(
      notJson.transcribeWav(path),
      throwsA(
        isA<LiteLlmSttException>().having((e) => e.code, 'code', 'response'),
      ),
    );
  });

  test('rejects missing settings, bad input and cancelled jobs', () async {
    var calls = 0;
    final service = _service((_) async {
      calls++;
      return _json({'text': 'unused'});
    });
    final path = await _writeWav(
      _wav(sampleRate: 16000, channels: 1, frames: 1600),
    );

    service.baseUrl = null;
    expect(service.isConfigured, isFalse);
    await expectLater(
      service.transcribeWav(path),
      throwsA(isA<LiteLlmSttException>().having((e) => e.code, 'code', 'config')),
    );
    service.baseUrl = 'ftp://llm.example.test/v1';
    expect(service.isConfigured, isFalse);
    service
      ..baseUrl = _base
      ..apiKey = ' ';
    expect(service.isConfigured, isFalse);
    service.apiKey = _key;
    expect(service.isConfigured, isTrue);

    final notWav = await _writeWav(Uint8List.fromList(List.filled(128, 7)));
    await expectLater(
      service.transcribeWav(notWav),
      throwsA(isA<LiteLlmSttException>().having((e) => e.code, 'code', 'audio')),
    );
    await expectLater(
      service.transcribeWav('$path.missing'),
      throwsA(isA<LiteLlmSttException>().having((e) => e.code, 'code', 'audio')),
    );
    await expectLater(
      service.transcribeWav(path, isCurrent: () => false),
      throwsA(
        isA<LiteLlmSttException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    expect(calls, 0);
  });

  test('transcriptionUri normalises the base URL', () {
    expect(
      LiteLlmSttService.transcriptionUri('  https://llm.example.test/v1//  ')
          .toString(),
      'https://llm.example.test/v1/audio/transcriptions',
    );
    expect(LiteLlmSttService.transcriptionUri(''), isNull);
    expect(LiteLlmSttService.transcriptionUri('llm.example.test'), isNull);
    expect(LiteLlmSttService.transcriptionUri(null), isNull);
  });

  test('encodeMono16kWav averages channels and resamples', () {
    final stereo = _wav(
      sampleRate: 48000,
      channels: 2,
      frames: 4800,
      sample: (_, channel) => channel == 0 ? 1000 : 3000,
    );
    final out = encodeMono16kWav(
      Uint8List.sublistView(stereo, 44),
      channels: 2,
      sampleRate: 48000,
    );
    final view = ByteData.sublistView(out);
    expect(view.getUint32(24, Endian.little), 16000);
    expect(view.getUint16(22, Endian.little), 1);
    expect(out.length, 44 + 1600 * 2);
    expect(view.getInt16(44 + 800 * 2, Endian.little), closeTo(2000, 1));

    final cd = _wav(sampleRate: 44100, channels: 1, frames: 44100);
    final resampled = encodeMono16kWav(
      Uint8List.sublistView(cd, 44),
      channels: 1,
      sampleRate: 44100,
    );
    expect(resampled.length, 44 + 16000 * 2);
  });

  test('mergeSegmentTexts drops repeated overlap text only', () {
    expect(LiteLlmSttService.mergeSegmentTexts(['', ' 甲乙丙丁 ', '']), '甲乙丙丁');
    expect(
      LiteLlmSttService.mergeSegmentTexts(['hello world', 'brand new']),
      'hello world\nbrand new',
    );
    expect(
      LiteLlmSttService.mergeSegmentTexts(['今天天气很好', '天气很好我们出去']),
      '今天天气很好\n我们出去',
    );
  });

  test('settings keep LiteLLM fields and the provider round-trips', () {
    final settings = AppSettings.fromJson({
      'speechProvider': 'litellm',
      'liteLlmBaseUrl': _base,
      'liteLlmApiKey': _key,
      'liteLlmModel': 'azure-gpt-transcribe',
    });
    expect(settings.speechProvider, SttProvider.litellm);
    expect(settings.liteLlmBaseUrl, _base);
    expect(settings.liteLlmApiKey, _key);
    expect(settings.liteLlmModel, 'azure-gpt-transcribe');
    final json = settings.toJson();
    expect(json['liteLlmBaseUrl'], _base);
    expect(json['liteLlmModel'], 'azure-gpt-transcribe');
    expect(AppSettings.fromJson(json).liteLlmApiKey, _key);
    final empty = const AppSettings().toJson();
    expect(empty.containsKey('liteLlmBaseUrl'), isFalse);
    expect(empty.containsKey('liteLlmApiKey'), isFalse);
    expect(empty.containsKey('liteLlmModel'), isFalse);
    expect(
      settings.copyWith(autoTranscribe: false).liteLlmModel,
      'azure-gpt-transcribe',
    );
  });

  test('controller routes LiteLLM file transcription and skips live STT', () async {
    final path = await _writeWav(
      _wav(sampleRate: 16000, channels: 1, frames: 16000),
    );
    var calls = 0;
    final service =
        LiteLlmSttService(
            client: MockClient((request) async {
              calls++;
              expect(request.url.path, '/v1/audio/transcriptions');
              return _json({'text': 'LiteLLM transcript'});
            }),
          )
          ..baseUrl = _base
          ..apiKey = _key
          ..model = 'azure-gpt-transcribe';
    final c = RecorderController(
      loadPersistedState: false,
      liteLlmSpeech: service,
    )..speechProvider = SttProvider.litellm;
    addTearDown(c.dispose);

    expect(c.sttConfigured, isTrue);
    expect(c.liteLlmConfigured, isTrue);
    expect(c.conversationModeAvailable, isFalse);
    expect(c.sonioxTranslationModeAvailable, isFalse);
    await c.transcribeLocalFile(path);
    final ref = RecordingReference(path: path);
    expect(calls, 1);
    expect(c.recordingView(ref).text, 'LiteLLM transcript');
    expect(c.recordingView(ref).provider, SttProvider.litellm);
  });
}
