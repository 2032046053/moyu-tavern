import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/features/presets/domain/prompt_preset.dart';

void main() {
  group('PresetSampling metadata preservation', () {
    test('round-trips ST thinking, reasoning_effort, prefill and regex_scripts', () {
      final raw = <String, dynamic>{
        'temperature': 0.95,
        'top_p': 0.91,
        'top_k': 40,
        'min_p': 0.05,
        'frequency_penalty': 0.1,
        'presence_penalty': 0.2,
        'max_tokens': 4096,
        'squash_mid_system': true,
        'thinkingBudget': 4096,
        'thinking_mode': 'control',
        'reasoning_effort': 'high',
        'assistant_prefill': '<thinking>\n',
        'regex_scripts': [
          {
            'scriptName': '测试正则',
            'findRegex': '/foo/g',
            'replaceString': 'bar',
          },
        ],
      };

      final parsed = PresetSampling.fromJson(raw);
      expect(parsed.temperature, 0.95);
      expect(parsed.thinkingBudget, 4096);
      expect(parsed.thinkingMode, 'control');
      expect(parsed.reasoningEffort, 'high');
      expect(parsed.assistantPrefill, '<thinking>\n');
      expect(parsed.regexScripts.length, 1);

      final updated = parsed.copyWith(temperature: 1.05);
      final encoded = updated.toJson();
      expect(encoded['temperature'], 1.05);
      expect(encoded['thinkingBudget'], 4096);
      expect(encoded['thinking_mode'], 'control');
      expect(encoded['reasoning_effort'], 'high');
      expect(encoded['assistant_prefill'], '<thinking>\n');
      expect((encoded['regex_scripts'] as List).length, 1);
    });
  });
}
