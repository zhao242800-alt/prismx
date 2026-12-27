import 'dart:convert';
import 'dart:io';

/// Patches an upstream singularity bug in `liquid_glass_widgets`'s
/// `shaders/sdf.glsl` (`sdfEllipse` and `sdfEllipseGrad`).
///
/// The stock approximate formula `(k1 * (k1 - 1.0)) / max(k2, 1e-4)` has two
/// singularities near the origin:
/// 1. At `p = (0, 0)` on high-DPI screens, `k2 < 1e-4` clamps the value to
///    `0.0`, producing a center pinhole dot on circular `LiquidOval` buttons.
/// 2. Whenever `r.x != r.y` (stretched ellipse), `lim_{p->0}` equals `-r.x`
///    along X and `-r.y` along Y — a discontinuous cliff at the origin whose
///    5-tap finite-difference gradient spikes and produces twin bright dots
///    inside stretched buttons.
///
/// Replacing `sdfEllipse` with Inigo Quilez's exact Euclidean ellipse SDF
/// keeps `|grad(sd)| == 1` and `sd` continuous everywhere for both circles
/// and arbitrarily stretched ellipses.
void main() {
  final configFile = File('.dart_tool/package_config.json');
  if (!configFile.existsSync()) {
    stderr.writeln(
      'Missing .dart_tool/package_config.json — run `flutter pub get` first.',
    );
    exitCode = 1;
    return;
  }

  final config =
      jsonDecode(configFile.readAsStringSync()) as Map<String, Object?>;
  final packages = (config['packages'] as List<Object?>?) ?? const [];
  String? rootUri;
  for (final entry in packages) {
    if (entry is Map<String, Object?> &&
        entry['name'] == 'liquid_glass_widgets') {
      rootUri = entry['rootUri'] as String?;
      break;
    }
  }
  if (rootUri == null) {
    stderr.writeln(
      'Package `liquid_glass_widgets` not found in package_config.json.',
    );
    exitCode = 1;
    return;
  }

  final pkgDir = Directory.fromUri(configFile.uri.resolve(rootUri));
  final sdfFile = File(
    '${pkgDir.path}${Platform.pathSeparator}shaders${Platform.pathSeparator}sdf.glsl',
  );
  if (!sdfFile.existsSync()) {
    stderr.writeln('Shader file not found: ${sdfFile.path}');
    exitCode = 1;
    return;
  }

  final raw = sdfFile.readAsStringSync();
  const marker = '// prismx-sdf-ellipse-exact-v2';
  if (raw.contains(marker)) {
    stdout.writeln(
      'liquid_glass_widgets sdf.glsl already patched (v2): ${sdfFile.path}',
    );
    return;
  }

  final lineEnding = raw.contains('\r\n') ? '\r\n' : '\n';
  final normalized = raw.replaceAll('\r\n', '\n');

  const exactSdfEllipse = '''$marker
float sdfEllipse(vec2 p, vec2 ab) {
    ab = max(ab, vec2(1e-4));
    if (abs(ab.x - ab.y) < 1e-3 * max(ab.x, ab.y)) {
        return length(p) - 0.5 * (ab.x + ab.y);
    }
    p = abs(p);
    if (p.x > p.y) {
        p = p.yx;
        ab = ab.yx;
    }
    float l = ab.y * ab.y - ab.x * ab.x;
    float m = ab.x * p.x / l;
    float m2 = m * m;
    float n = ab.y * p.y / l;
    float n2 = n * n;
    float c = (m2 + n2 - 1.0) / 3.0;
    float c3 = c * c * c;
    float q = c3 + m2 * n2 * 2.0;
    float d = c3 + m2 * n2;
    float g = m + m * n2;
    float co;
    if (d < 0.0) {
        float h = acos(clamp(q / c3, -1.0, 1.0)) / 3.0;
        float s = cos(h);
        float t = sin(h) * sqrt(3.0);
        float rx = sqrt(max(0.0, -c * (s + t + 2.0) + m2));
        float ry = sqrt(max(0.0, -c * (s - t + 2.0) + m2));
        co = (ry + sign(l) * rx + abs(g) / max(rx * ry, 1e-6) - m) * 0.5;
    } else {
        float h = 2.0 * m * n * sqrt(max(0.0, d));
        float qph = q + h;
        float qmh = q - h;
        float s = abs(qph) > 1e-12 ? sign(qph) * pow(abs(qph), 1.0 / 3.0) : 0.0;
        float u = abs(qmh) > 1e-12 ? sign(qmh) * pow(abs(qmh), 1.0 / 3.0) : 0.0;
        float rx = -s - u - c * 4.0 + 2.0 * m2;
        float ry = (s - u) * sqrt(3.0);
        float rm = sqrt(rx * rx + ry * ry);
        co = (ry / max(sqrt(max(0.0, rm - rx)), 1e-6) + 2.0 * g / max(rm, 1e-6) - m) * 0.5;
    }
    co = clamp(co, 0.0, 1.0);
    vec2 r = ab * vec2(co, sqrt(max(0.0, 1.0 - co * co)));
    float sgn = (p.y < r.y || (p.y == r.y && p.x < r.x)) ? -1.0 : 1.0;
    return length(r - p) * sgn;
}''';

  const exactSdfEllipseGrad = '''vec3 sdfEllipseGrad(vec2 p, vec2 r) {
    r = max(r, vec2(1e-4));
    float d = sdfEllipse(p, r);
    float s = max(r.x, r.y);
    vec2 a = r / s;
    vec2 q = p / s;
    vec2 qInvA2 = q / (a * a);
    float k2 = length(qInvA2);
    vec2 g = k2 > 1e-6 ? (qInvA2 / k2) : vec2(0.0, 1.0);
    return vec3(d, g);
}''';

  final ellipseRegex = RegExp(
    r'(?:\/\/ prismx-sdf-ellipse-center-fix\n)?float sdfEllipse\(vec2 p, vec2 [a-zA-Z]+\) \{[\s\S]*?\n\}',
  );
  final ellipseGradRegex = RegExp(
    r'vec3 sdfEllipseGrad\(vec2 p, vec2 r\) \{[\s\S]*?\n\}',
  );

  if (!ellipseRegex.hasMatch(normalized) ||
      !ellipseGradRegex.hasMatch(normalized)) {
    stderr.writeln(
      'Could not locate sdfEllipse / sdfEllipseGrad in ${sdfFile.path}.',
    );
    exitCode = 1;
    return;
  }

  final updated = normalized
      .replaceFirst(ellipseRegex, exactSdfEllipse)
      .replaceFirst(ellipseGradRegex, exactSdfEllipseGrad)
      .replaceAll('\n', lineEnding);

  sdfFile.writeAsStringSync(updated);
  final now = DateTime.now();
  final shadersDir = Directory(
    '${pkgDir.path}${Platform.pathSeparator}shaders',
  );
  for (final entity in shadersDir.listSync()) {
    if (entity is File && entity.path.endsWith('.frag')) {
      entity.setLastModifiedSync(now);
    }
  }
  stdout.writeln(
    'Patched exact sdfEllipse & sdfEllipseGrad (v2) in ${sdfFile.path}',
  );
}
