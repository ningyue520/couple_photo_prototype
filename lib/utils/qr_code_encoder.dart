import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

/// ISO/IEC 18004 标准 QR Code 纠错等级。
enum QrErrorCorrectionLevel {
  /// L 级：约 7% 容错恢复能力。
  low(formatBits: 1, tableIndex: 0),

  /// M 级：约 15% 容错恢复能力。
  medium(formatBits: 0, tableIndex: 1),

  /// Q 级：约 25% 容错恢复能力（推荐用于居中微章）。
  quartile(formatBits: 3, tableIndex: 2),

  /// H 级：约 30% 容错恢复能力。
  high(formatBits: 2, tableIndex: 3);

  const QrErrorCorrectionLevel({
    required this.formatBits,
    required this.tableIndex,
  });

  /// ISO/IEC 18004 Table 12 格式信息中的 2-bit 纠错指示值。
  final int formatBits;

  /// 内部查表索引（0=L, 1=M, 2=Q, 3=H）。
  final int tableIndex;
}

/// 不可变 ISO/IEC 18004 标准 QR Code 矩阵。
@immutable
class QrCodeMatrix {
  QrCodeMatrix({
    required this.version,
    required this.errorCorrectionLevel,
    required this.maskPattern,
    required Uint8List modules,
    required Uint8List functionMask,
  }) : size = version * 4 + 17,
       _modules = Uint8List.fromList(modules),
       _functionMask = Uint8List.fromList(functionMask) {
    final expected = size * size;
    if (_modules.length != expected || _functionMask.length != expected) {
      throw ArgumentError(
        'QR 矩阵长度不匹配：期望 $expected，实际 ${_modules.length}/${_functionMask.length}',
      );
    }
  }

  /// QR Code 版本号（1..18）。
  final int version;

  /// 矩阵边长模块数（`4 * version + 17`，21..89）。
  final int size;

  /// 实际采用的纠错等级。
  final QrErrorCorrectionLevel errorCorrectionLevel;

  /// 经 4 项标准惩罚评分自动选优的 Mask 编号（0..7）。
  final int maskPattern;

  final Uint8List _modules;
  final Uint8List _functionMask;

  /// 查询 `(row, col)` 处是否为深色模块；越界安全返回 `false`。
  bool moduleAt(int row, int col) {
    if (row < 0 || row >= size || col < 0 || col >= size) return false;
    return _modules[row * size + col] != 0;
  }

  /// 查询 `(row, col)` 是否属于功能图形区（定位符、分隔符、校正符、时序线、格式/版本信息）。
  bool isFunctionModule(int row, int col) {
    if (row < 0 || row >= size || col < 0 || col >= size) return false;
    return _functionMask[row * size + col] != 0;
  }

  /// 查询坐标是否落在 3 个 7×7 定位符区域内；越界安全返回 `false`。
  bool isInFinderPattern(int row, int col) {
    if (row < 0 || col < 0 || row >= size || col >= size) return false;
    if (row < 7 && col < 7) return true;
    if (row < 7 && col >= size - 7) return true;
    if (row >= size - 7 && col < 7) return true;
    return false;
  }
}

/// 零外部依赖纯 Dart ISO/IEC 18004 标准 QR Code 编码器（Byte Mode / UTF-8 / Version 1..18）。
class QrCodeEncoder {
  const QrCodeEncoder._();

  static const int minVersion = 1;
  static const int maxVersion = 18;

  /// ISO/IEC 18004 Table 9：Version 1..18 每块 RS 纠错码字数（按 L/M/Q/H 索引）。
  static const List<List<int>> _eccCodewordsPerBlock = <List<int>>[
    // L (index 0): v1..v18
    <int>[7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30],
    // M (index 1): v1..v18
    <int>[10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26],
    // Q (index 2): v1..v18
    <int>[13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28],
    // H (index 3): v1..v18
    <int>[17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28],
  ];

  /// ISO/IEC 18004 Table 9：Version 1..18 RS 纠错总分块数（按 L/M/Q/H 索引）。
  static const List<List<int>> _numErrorCorrectionBlocks = <List<int>>[
    // L (index 0): v1..v18
    <int>[1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6],
    // M (index 1): v1..v18
    <int>[1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13],
    // Q (index 2): v1..v18
    <int>[1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18],
    // H (index 3): v1..v18
    <int>[1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21],
  ];

  /// ISO/IEC 18004 Annex E：Version 1..18 校正图形中心坐标表。
  static const List<List<int>> _alignmentPatternPositions = <List<int>>[
    <int>[], // v1
    <int>[6, 18], // v2
    <int>[6, 22], // v3
    <int>[6, 26], // v4
    <int>[6, 30], // v5
    <int>[6, 34], // v6
    <int>[6, 22, 38], // v7
    <int>[6, 24, 42], // v8
    <int>[6, 26, 46], // v9
    <int>[6, 28, 50], // v10
    <int>[6, 30, 54], // v11
    <int>[6, 32, 58], // v12
    <int>[6, 34, 62], // v13
    <int>[6, 26, 46, 66], // v14
    <int>[6, 26, 48, 70], // v15
    <int>[6, 26, 50, 74], // v16
    <int>[6, 30, 54, 78], // v17
    <int>[6, 30, 56, 82], // v18
  ];

  /// 将任意 UTF-8 字符串按 ISO/IEC 18004 Byte Mode 编码为标准 QR Code 矩阵。
  ///
  /// 自动选择可容纳载荷的最小 Version（1..18），支持全部 4 级纠错与 8 种 Mask 选优。
  static QrCodeMatrix encode(
    String data, {
    QrErrorCorrectionLevel ecc = QrErrorCorrectionLevel.medium,
  }) {
    final Uint8List payload = Uint8List.fromList(utf8.encode(data));
    final int version = _selectMinVersion(payload.length, ecc);
    final Uint8List dataCodewords = _buildDataCodewords(payload, version, ecc);
    final Uint8List allCodewords = _addEccAndInterleave(
      dataCodewords,
      version,
      ecc,
    );
    return _buildMatrix(allCodewords, version, ecc);
  }

  /// 计算指定 [ecc] 与 [mask] 对应的 15-bit BCH 格式信息（已异或 `0x5412`）。
  static int computeFormatBits(QrErrorCorrectionLevel ecc, int mask) {
    final int data = (ecc.formatBits << 3) | (mask & 0x07);
    int rem = data;
    for (int i = 0; i < 10; i++) {
      rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    return ((data << 10) | rem) ^ 0x5412;
  }

  /// 计算 Version >= 7 的 18-bit BCH 版本信息（生成多项式 `0x1F25`）。
  static int computeVersionBits(int version) {
    if (version < 7 || version > 40) {
      throw RangeError.range(version, 7, 40, 'version');
    }
    int rem = version;
    for (int i = 0; i < 12; i++) {
      rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
    }
    return (version << 12) | rem;
  }

  /// 计算指定 Version 可用于数据与纠错码字的总原始比特数。
  static int _numRawDataModules(int version) {
    int result = (16 * version + 128) * version + 64;
    if (version >= 2) {
      final int numAlign = (version ~/ 7) + 2;
      result -= (25 * numAlign - 10) * numAlign - 55;
      if (version >= 7) {
        result -= 36;
      }
    }
    return result;
  }

  /// 计算指定 Version 与 ECC 级别下可承载的数据码字总数。
  static int _numDataCodewords(int version, QrErrorCorrectionLevel ecc) {
    final int totalCodewords = _numRawDataModules(version) ~/ 8;
    final int eccPerBlock =
        _eccCodewordsPerBlock[ecc.tableIndex][version - 1];
    final int numBlocks =
        _numErrorCorrectionBlocks[ecc.tableIndex][version - 1];
    return totalCodewords - eccPerBlock * numBlocks;
  }

  static int _byteCountIndicatorBits(int version) => version <= 9 ? 8 : 16;

  static int _selectMinVersion(int byteLength, QrErrorCorrectionLevel ecc) {
    for (int v = minVersion; v <= maxVersion; v++) {
      final int capacityBits = _numDataCodewords(v, ecc) * 8;
      final int requiredBits = 4 + _byteCountIndicatorBits(v) + byteLength * 8;
      if (requiredBits <= capacityBits) {
        return v;
      }
    }
    throw ArgumentError(
      'QR 载荷超出 Version $maxVersion（${ecc.name}）容量上限：$byteLength bytes',
    );
  }

  static Uint8List _buildDataCodewords(
    Uint8List payload,
    int version,
    QrErrorCorrectionLevel ecc,
  ) {
    final int dataCodewordsCount = _numDataCodewords(version, ecc);
    final int capacityBits = dataCodewordsCount * 8;
    final _BitBuffer bits = _BitBuffer(capacityBits);

    // Byte Mode indicator: 0100
    bits.appendBits(0x4, 4);
    // Character count indicator: Version 1..9 为 8 位，Version 10..18 为 16 位
    bits.appendBits(payload.length, _byteCountIndicatorBits(version));
    for (final int byte in payload) {
      bits.appendBits(byte, 8);
    }

    // Terminator (最多 4 个 0)
    final int terminatorLen = math.min(4, capacityBits - bits.length);
    bits.appendBits(0, terminatorLen);

    // 补 0 对齐至字节边界
    final int padToByte = (8 - (bits.length % 8)) % 8;
    bits.appendBits(0, padToByte);

    // 交替填充 0xEC / 0x11 直至填满数据码字容量
    for (int padByte = 0xEC; bits.length < capacityBits; padByte ^= 0xEC ^ 0x11) {
      bits.appendBits(padByte, 8);
    }

    return bits.toBytes();
  }

  static Uint8List _addEccAndInterleave(
    Uint8List data,
    int version,
    QrErrorCorrectionLevel ecc,
  ) {
    final int rawCodewords = _numRawDataModules(version) ~/ 8;
    final int numBlocks =
        _numErrorCorrectionBlocks[ecc.tableIndex][version - 1];
    final int blockEccLen =
        _eccCodewordsPerBlock[ecc.tableIndex][version - 1];
    final int numShortBlocks = numBlocks - (rawCodewords % numBlocks);
    final int shortBlockLen = rawCodewords ~/ numBlocks;
    final int shortDataLen = shortBlockLen - blockEccLen;

    final Uint8List rsDivisor = _rsComputeDivisor(blockEccLen);
    final List<Uint8List> dataBlocks = <Uint8List>[];
    final List<Uint8List> eccBlocks = <Uint8List>[];

    int offset = 0;
    for (int i = 0; i < numBlocks; i++) {
      final int datLen = shortDataLen + (i < numShortBlocks ? 0 : 1);
      final Uint8List block = Uint8List.sublistView(data, offset, offset + datLen);
      offset += datLen;
      dataBlocks.add(block);
      eccBlocks.add(_rsComputeRemainder(block, rsDivisor));
    }

    final Uint8List result = Uint8List(rawCodewords);
    int writeIdx = 0;
    // 交错数据码字
    for (int i = 0; i <= shortDataLen; i++) {
      for (int j = 0; j < numBlocks; j++) {
        if (i == shortDataLen && j < numShortBlocks) continue;
        result[writeIdx++] = dataBlocks[j][i];
      }
    }
    // 交错纠错码字
    for (int i = 0; i < blockEccLen; i++) {
      for (int j = 0; j < numBlocks; j++) {
        result[writeIdx++] = eccBlocks[j][i];
      }
    }
    return result;
  }

  /// GF(2^8) 乘法（本原多项式 `0x11D`: `x^8 + x^4 + x^3 + x^2 + 1`）。
  static int _gfMultiply(int x, int y) {
    int z = 0;
    for (int i = 7; i >= 0; i--) {
      z = (z << 1) ^ ((z >> 7) * 0x11D);
      z ^= ((y >> i) & 1) * x;
    }
    return z;
  }

  /// 生成阶数为 [degree] 的 Reed-Solomon 生成多项式系数（省略首项 1）。
  static Uint8List _rsComputeDivisor(int degree) {
    final Uint8List result = Uint8List(degree);
    result[degree - 1] = 1;
    int root = 1;
    for (int i = 0; i < degree; i++) {
      for (int j = 0; j < degree; j++) {
        result[j] = _gfMultiply(result[j], root);
        if (j + 1 < degree) {
          result[j] ^= result[j + 1];
        }
      }
      root = _gfMultiply(root, 0x02);
    }
    return result;
  }

  /// 计算 [data] 除以 Reed-Solomon 生成多项式 [divisor] 的余式（即纠错码字）。
  static Uint8List _rsComputeRemainder(Uint8List data, Uint8List divisor) {
    final int degree = divisor.length;
    final Uint8List result = Uint8List(degree);
    for (final int b in data) {
      final int factor = b ^ result[0];
      for (int i = 0; i < degree - 1; i++) {
        result[i] = result[i + 1];
      }
      result[degree - 1] = 0;
      for (int i = 0; i < degree; i++) {
        result[i] ^= _gfMultiply(divisor[i], factor);
      }
    }
    return result;
  }

  static QrCodeMatrix _buildMatrix(
    Uint8List codewords,
    int version,
    QrErrorCorrectionLevel ecc,
  ) {
    final int size = version * 4 + 17;
    final Uint8List modules = Uint8List(size * size);
    final Uint8List isFunction = Uint8List(size * size);

    void setFunction(int row, int col, bool isDark) {
      final int idx = row * size + col;
      modules[idx] = isDark ? 1 : 0;
      isFunction[idx] = 1;
    }

    // 1. Timing Patterns（第 6 行与第 6 列）
    for (int i = 0; i < size; i++) {
      setFunction(6, i, i % 2 == 0);
      setFunction(i, 6, i % 2 == 0);
    }

    // 2. 三个 Finder Patterns + 1-module 白色 Separator
    void drawFinder(int centerRow, int centerCol) {
      for (int dy = -4; dy <= 4; dy++) {
        for (int dx = -4; dx <= 4; dx++) {
          final int r = centerRow + dy;
          final int c = centerCol + dx;
          if (r < 0 || r >= size || c < 0 || c >= size) continue;
          final int dist = math.max(dx.abs(), dy.abs());
          setFunction(r, c, dist != 2 && dist != 4);
        }
      }
    }

    drawFinder(3, 3);
    drawFinder(3, size - 4);
    drawFinder(size - 4, 3);

    // 3. Alignment Patterns（Version >= 2）
    final List<int> alignPos = _alignmentPatternPositions[version - 1];
    final int alignCount = alignPos.length;
    for (int i = 0; i < alignCount; i++) {
      for (int j = 0; j < alignCount; j++) {
        if ((i == 0 && j == 0) ||
            (i == 0 && j == alignCount - 1) ||
            (i == alignCount - 1 && j == 0)) {
          continue;
        }
        final int cr = alignPos[i];
        final int cc = alignPos[j];
        for (int dy = -2; dy <= 2; dy++) {
          for (int dx = -2; dx <= 2; dx++) {
            final int dist = math.max(dx.abs(), dy.abs());
            setFunction(cr + dy, cc + dx, dist != 1);
          }
        }
      }
    }

    // 4. 预留 Format Information 与固定 Dark Module
    void drawFormatBits(int mask) {
      final int bits = computeFormatBits(ecc, mask);
      // 副本 1：左上角周围
      for (int i = 0; i <= 5; i++) {
        setFunction(i, 8, ((bits >> i) & 1) != 0);
      }
      setFunction(7, 8, ((bits >> 6) & 1) != 0);
      setFunction(8, 8, ((bits >> 7) & 1) != 0);
      setFunction(8, 7, ((bits >> 8) & 1) != 0);
      for (int i = 9; i < 15; i++) {
        setFunction(8, 14 - i, ((bits >> i) & 1) != 0);
      }
      // 副本 2：右上水平行与左下垂直列
      for (int i = 0; i < 8; i++) {
        setFunction(8, size - 1 - i, ((bits >> i) & 1) != 0);
      }
      for (int i = 8; i < 15; i++) {
        setFunction(size - 15 + i, 8, ((bits >> i) & 1) != 0);
      }
      // 固定 Dark Module：(4 * version + 9, 8) == (size - 8, 8)
      setFunction(size - 8, 8, true);
    }

    // 先以占位 mask=0 标记功能位，防止数据填充覆盖
    drawFormatBits(0);

    // 5. Version Information（Version >= 7，BCH(18, 6)）
    if (version >= 7) {
      final int vBits = computeVersionBits(version);
      for (int i = 0; i < 18; i++) {
        final bool bit = ((vBits >> i) & 1) != 0;
        final int a = size - 11 + (i % 3);
        final int b = i ~/ 3;
        setFunction(a, b, bit);
        setFunction(b, a, bit);
      }
    }

    // 6. 蛇形双列填充数据与纠错码字比特
    int bitIndex = 0;
    final int totalBits = codewords.length * 8;
    for (int right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (int vert = 0; vert < size; vert++) {
        final bool upward = ((right + 1) & 2) == 0;
        final int y = upward ? (size - 1 - vert) : vert;
        for (int j = 0; j < 2; j++) {
          final int x = right - j;
          final int idx = y * size + x;
          if (isFunction[idx] != 0) continue;
          bool dark = false;
          if (bitIndex < totalBits) {
            dark = ((codewords[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1) != 0;
            bitIndex++;
          }
          modules[idx] = dark ? 1 : 0;
        }
      }
    }

    // 7. 评估 8 种 Mask 模式并按 ISO/IEC 18004 标准惩罚评分选优
    int bestMask = 0;
    int minPenalty = 1 << 30;
    for (int mask = 0; mask < 8; mask++) {
      _applyMask(modules, isFunction, size, mask);
      drawFormatBits(mask);
      final int penalty = _computePenaltyScore(modules, size);
      if (penalty < minPenalty) {
        minPenalty = penalty;
        bestMask = mask;
      }
      // 异或还原以评估下一组 Mask
      _applyMask(modules, isFunction, size, mask);
    }

    // 8. 应用最优 Mask 并写入最终 Format Information
    _applyMask(modules, isFunction, size, bestMask);
    drawFormatBits(bestMask);

    return QrCodeMatrix(
      version: version,
      errorCorrectionLevel: ecc,
      maskPattern: bestMask,
      modules: modules,
      functionMask: isFunction,
    );
  }

  static void _applyMask(
    Uint8List modules,
    Uint8List isFunction,
    int size,
    int mask,
  ) {
    for (int y = 0; y < size; y++) {
      final int rowOffset = y * size;
      for (int x = 0; x < size; x++) {
        final int idx = rowOffset + x;
        if (isFunction[idx] != 0) continue;
        final bool invert = switch (mask) {
          0 => (x + y) % 2 == 0,
          1 => y % 2 == 0,
          2 => x % 3 == 0,
          3 => (x + y) % 3 == 0,
          4 => ((x ~/ 3) + (y ~/ 2)) % 2 == 0,
          5 => (x * y) % 2 + (x * y) % 3 == 0,
          6 => ((x * y) % 2 + (x * y) % 3) % 2 == 0,
          7 => ((x + y) % 2 + (x * y) % 3) % 2 == 0,
          _ => false,
        };
        if (invert) {
          modules[idx] ^= 1;
        }
      }
    }
  }

  /// ISO/IEC 18004 Section 7.8.3.1 四项标准惩罚评分（N1=3, N2=3, N3=40, N4=10）。
  static int _computePenaltyScore(Uint8List modules, int size) {
    const int penaltyN1 = 3;
    const int penaltyN2 = 3;
    const int penaltyN3 = 40;
    const int penaltyN4 = 10;

    int score = 0;
    final List<int> runHistory = List<int>.filled(7, 0);

    int finderPenaltyCountPatterns(List<int> hist) {
      final int n = hist[1];
      if (n <= 0) return 0;
      final bool core =
          hist[2] == n && hist[3] == 3 * n && hist[4] == n && hist[5] == n;
      if (!core) return 0;
      int matches = 0;
      if (hist[0] >= 4 * n && hist[6] >= n) matches++;
      if (hist[6] >= 4 * n && hist[0] >= n) matches++;
      return matches;
    }

    void pushHistory(int currentRunLength) {
      if (runHistory[0] == 0) {
        currentRunLength += size;
      }
      for (int i = runHistory.length - 1; i >= 1; i--) {
        runHistory[i] = runHistory[i - 1];
      }
      runHistory[0] = currentRunLength;
    }

    int terminateAndCount(bool currentRunColor, int currentRunLength) {
      if (currentRunColor) {
        pushHistory(currentRunLength);
        currentRunLength = 0;
      }
      currentRunLength += size;
      pushHistory(currentRunLength);
      return finderPenaltyCountPatterns(runHistory);
    }

    // Rule 1 & Rule 3：逐行扫描
    for (int y = 0; y < size; y++) {
      bool runColor = false;
      int runX = 0;
      runHistory.fillRange(0, runHistory.length, 0);
      final int rowOffset = y * size;
      for (int x = 0; x < size; x++) {
        final bool color = modules[rowOffset + x] != 0;
        if (color == runColor) {
          runX++;
          if (runX == 5) {
            score += penaltyN1;
          } else if (runX > 5) {
            score++;
          }
        } else {
          if (!runColor) {
            // 刚结束一段浅色游程，前面已经压入深色游程
            pushHistory(runX);
            score += finderPenaltyCountPatterns(runHistory) * penaltyN3;
          } else {
            pushHistory(runX);
          }
          runColor = color;
          runX = 1;
        }
      }
      score += terminateAndCount(runColor, runX) * penaltyN3;
    }

    // Rule 1 & Rule 3：逐列扫描
    for (int x = 0; x < size; x++) {
      bool runColor = false;
      int runY = 0;
      runHistory.fillRange(0, runHistory.length, 0);
      for (int y = 0; y < size; y++) {
        final bool color = modules[y * size + x] != 0;
        if (color == runColor) {
          runY++;
          if (runY == 5) {
            score += penaltyN1;
          } else if (runY > 5) {
            score++;
          }
        } else {
          if (!runColor) {
            pushHistory(runY);
            score += finderPenaltyCountPatterns(runHistory) * penaltyN3;
          } else {
            pushHistory(runY);
          }
          runColor = color;
          runY = 1;
        }
      }
      score += terminateAndCount(runColor, runY) * penaltyN3;
    }

    // Rule 2：2×2 同色块
    for (int y = 0; y < size - 1; y++) {
      final int r0 = y * size;
      final int r1 = (y + 1) * size;
      for (int x = 0; x < size - 1; x++) {
        final int c = modules[r0 + x];
        if (c == modules[r0 + x + 1] &&
            c == modules[r1 + x] &&
            c == modules[r1 + x + 1]) {
          score += penaltyN2;
        }
      }
    }

    // Rule 4：深浅模块占比均衡度（严格遵循 ISO/IEC 18004 Table 11：每偏离 50% 达 5% 加 10 分）
    int darkCount = 0;
    for (int i = 0; i < modules.length; i++) {
      if (modules[i] != 0) darkCount++;
    }
    final int total = size * size;
    final int k = (darkCount * 20 - total * 10).abs() ~/ total;
    if (k > 0) {
      score += k * penaltyN4;
    }
    return score;
  }
}

class _BitBuffer {
  _BitBuffer(int capacityBits) : _bytes = Uint8List((capacityBits + 7) >> 3);

  final Uint8List _bytes;
  int _bitLength = 0;

  int get length => _bitLength;

  void appendBits(int value, int bitCount) {
    for (int i = bitCount - 1; i >= 0; i--) {
      final int bit = (value >> i) & 1;
      if (bit != 0) {
        _bytes[_bitLength >> 3] |= 1 << (7 - (_bitLength & 7));
      }
      _bitLength++;
    }
  }

  Uint8List toBytes() => _bytes;
}

/// 二维码载荷超出 Version 18-L（718 B）容量上限时的自定义兜底构建器。
typedef QrCodeOverflowBuilder = Widget Function(
  BuildContext context,
  Object error,
);

/// 高定 ISO/IEC 18004 标准二维码视图组件：
/// - 完整 4-module 标准静区与高对比纯白纸底；
/// - 克制微圆角模块绘制与精准 7:5:3 定位锚，兼顾印刷级质感与手机毫秒级扫码识别率；
/// - 按 `(data, effectiveErrorCorrectionLevel)` 缓存编码矩阵，彻底消除高频刷新时的重复计算；
/// - 启用居中火漆微章时自动将纠错等级提升至至少 `quartile`（25% 容错）并严格限制遮盖直径 `<= 16%` 码区边长；
/// - 遇超容载荷自动逐级降级纠错（`H -> Q -> M -> L` 并隐藏中心章），仍超限则走受控占位绝不红屏崩溃。
class StandardQrCodeView extends StatefulWidget {
  const StandardQrCodeView({
    super.key,
    required this.data,
    this.size = 200,
    this.errorCorrectionLevel = QrErrorCorrectionLevel.medium,
    this.moduleColor = const Color(0xFF1F1C19),
    this.backgroundColor = Colors.white,
    this.borderRadius = 16,
    this.borderColor,
    this.quietZoneModules = 4,
    this.roundedModules = true,
    this.showCenterSeal = false,
    this.centerSealColor = const Color(0xFFA83A2F),
    this.centerSealSymbol = '♡',
    this.centerEmblem,
    this.semanticsLabel = '标准二维码',
    this.overflowBuilder,
  });

  final String data;
  final double size;
  final QrErrorCorrectionLevel errorCorrectionLevel;
  final Color moduleColor;
  final Color backgroundColor;
  final double borderRadius;
  final Color? borderColor;
  final int quietZoneModules;
  final bool roundedModules;
  final bool showCenterSeal;
  final Color centerSealColor;
  final String centerSealSymbol;
  final Widget? centerEmblem;
  final String semanticsLabel;
  final QrCodeOverflowBuilder? overflowBuilder;

  /// 当启用居中微章时，自动提升至 Q（25%）或保留 H（30%），确保遮盖不影响毫秒级识别。
  QrErrorCorrectionLevel get effectiveErrorCorrectionLevel {
    final bool hasCenterOverlay = showCenterSeal || centerEmblem != null;
    if (!hasCenterOverlay) return errorCorrectionLevel;
    return errorCorrectionLevel == QrErrorCorrectionLevel.high
        ? QrErrorCorrectionLevel.high
        : QrErrorCorrectionLevel.quartile;
  }

  @override
  State<StandardQrCodeView> createState() => _StandardQrCodeViewState();
}

class _StandardQrCodeViewState extends State<StandardQrCodeView> {
  static const double _minCenterOverlayDiameter = 14.0;

  String? _cachedData;
  QrErrorCorrectionLevel? _cachedRequestedEcc;
  QrCodeMatrix? _cachedMatrix;
  bool _suppressCenterOverlay = false;
  Object? _cachedError;

  @override
  void initState() {
    super.initState();
    _ensureEncoded();
  }

  @override
  void didUpdateWidget(covariant StandardQrCodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ensureEncoded();
  }

  static List<QrErrorCorrectionLevel> _fallbackEccOrder(
    QrErrorCorrectionLevel requested,
  ) => switch (requested) {
    QrErrorCorrectionLevel.high => const <QrErrorCorrectionLevel>[
      QrErrorCorrectionLevel.high,
      QrErrorCorrectionLevel.quartile,
      QrErrorCorrectionLevel.medium,
      QrErrorCorrectionLevel.low,
    ],
    QrErrorCorrectionLevel.quartile => const <QrErrorCorrectionLevel>[
      QrErrorCorrectionLevel.quartile,
      QrErrorCorrectionLevel.medium,
      QrErrorCorrectionLevel.low,
    ],
    QrErrorCorrectionLevel.medium => const <QrErrorCorrectionLevel>[
      QrErrorCorrectionLevel.medium,
      QrErrorCorrectionLevel.low,
    ],
    QrErrorCorrectionLevel.low => const <QrErrorCorrectionLevel>[
      QrErrorCorrectionLevel.low,
    ],
  };

  void _ensureEncoded() {
    final QrErrorCorrectionLevel targetEcc =
        widget.effectiveErrorCorrectionLevel;
    if (_cachedData == widget.data &&
        _cachedRequestedEcc == targetEcc &&
        (_cachedMatrix != null || _cachedError != null)) {
      return;
    }
    _cachedData = widget.data;
    _cachedRequestedEcc = targetEcc;
    _cachedMatrix = null;
    _cachedError = null;
    _suppressCenterOverlay = false;

    Object? lastError;
    for (final QrErrorCorrectionLevel level in _fallbackEccOrder(targetEcc)) {
      try {
        final QrCodeMatrix encoded = QrCodeEncoder.encode(
          widget.data,
          ecc: level,
        );
        _cachedMatrix = encoded;
        // 若因超容被迫降级到 M/L（容错 <= 15%），必须自动隐藏中心微章以免破坏可扫性
        _suppressCenterOverlay =
            level.tableIndex < QrErrorCorrectionLevel.quartile.tableIndex;
        return;
      } on ArgumentError catch (err) {
        lastError = err;
      }
    }
    _cachedError =
        lastError ?? ArgumentError('QR 载荷超出 Version ${QrCodeEncoder.maxVersion} 容量上限');
  }

  @override
  Widget build(BuildContext context) {
    _ensureEncoded();
    final double safeSize =
        (widget.size.isFinite && widget.size > 0.0) ? widget.size : 0.0;
    final double rawRadius =
        (widget.borderRadius.isFinite && widget.borderRadius > 0.0)
            ? widget.borderRadius
            : 0.0;
    final QrCodeMatrix? matrix = _cachedMatrix;

    if (matrix == null) {
      if (safeSize <= 0.0) {
        return Semantics(
          image: true,
          label: widget.semanticsLabel,
          child: const SizedBox.shrink(),
        );
      }
      final Object error = _cachedError ??
          ArgumentError('QR 载荷超出容量上限');
      final Widget fallbackContent = widget.overflowBuilder != null
          ? widget.overflowBuilder!(context, error)
          : Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.qr_code_2_rounded,
                        size: (safeSize * 0.24).clamp(16.0, 36.0),
                        color: widget.moduleColor.withValues(alpha: 0.45),
                      ),
                      if (safeSize >= 72.0) ...<Widget>[
                        const SizedBox(height: 6),
                        SizedBox(
                          width: math.max(48.0, safeSize - 24.0),
                          child: Text(
                            '内容过长，暂无法生成二维码',
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: widget.moduleColor.withValues(alpha: 0.72),
                              fontSize: 11,
                              height: 1.3,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
      return Semantics(
        image: true,
        label: widget.semanticsLabel,
        child: Container(
          width: safeSize,
          height: safeSize,
          decoration: BoxDecoration(
            color: widget.backgroundColor,
            borderRadius: BorderRadius.circular(
              math.min(rawRadius, safeSize * 0.25),
            ),
            border: widget.borderColor != null
                ? Border.all(color: widget.borderColor!, width: 0.6)
                : null,
          ),
          clipBehavior: Clip.antiAlias,
          child: fallbackContent,
        ),
      );
    }

    final int safeQuietZone = widget.quietZoneModules.clamp(4, 8);
    final double totalModules = (matrix.size + safeQuietZone * 2).toDouble();
    final double cell = safeSize / totalModules;
    final double quietZonePx = safeQuietZone * cell;
    // 钳位圆角不超过 quietZonePx * 0.75，防止暗色主题下高版本二维码四角静区跌破 4 modules
    final double clampedBorderRadius = math.max(
      0.0,
      math.min(rawRadius, quietZonePx * 0.75),
    );
    final bool hasCenterOverlay =
        (widget.showCenterSeal || widget.centerEmblem != null) &&
        !_suppressCenterOverlay;
    double? centerOverlayDiameter;
    if (hasCenterOverlay) {
      final double codeContentRatio = matrix.size / totalModules;
      // 严格约束遮盖直径 <= 16% 码区边长（半径 <= 8%），且 < 14px 时自动隐藏避免过挤或越界
      final double candidate = math.max(
        0.0,
        safeSize * codeContentRatio * 0.16,
      );
      if (candidate >= _minCenterOverlayDiameter) {
        centerOverlayDiameter = candidate;
      }
    }

    return Semantics(
      image: true,
      label: widget.semanticsLabel,
      child: Container(
        width: safeSize,
        height: safeSize,
        decoration: BoxDecoration(
          color: widget.backgroundColor,
          borderRadius: BorderRadius.circular(clampedBorderRadius),
          border: widget.borderColor != null
              ? Border.all(color: widget.borderColor!, width: 0.6)
              : null,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(clampedBorderRadius),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _StandardQrCodePainter(
                      matrix: matrix,
                      moduleColor: widget.moduleColor,
                      backgroundColor: widget.backgroundColor,
                      quietZoneModules: safeQuietZone,
                      roundedModules: widget.roundedModules,
                    ),
                  ),
                ),
              ),
              if (centerOverlayDiameter != null)
                SizedBox(
                  width: centerOverlayDiameter,
                  height: centerOverlayDiameter,
                  child: widget.centerEmblem ??
                      _SubtleWaxSealBadge(
                        diameter: centerOverlayDiameter,
                        sealColor: widget.centerSealColor,
                        ringColor: widget.backgroundColor,
                        symbol: widget.centerSealSymbol,
                      ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SubtleWaxSealBadge extends StatelessWidget {
  const _SubtleWaxSealBadge({
    required this.diameter,
    required this.sealColor,
    required this.ringColor,
    required this.symbol,
  });

  final double diameter;
  final Color sealColor;
  final Color ringColor;
  final String symbol;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: diameter,
      height: diameter,
      padding: EdgeInsets.all((diameter * 0.10).clamp(1.5, 3.0)),
      decoration: BoxDecoration(
        color: ringColor,
        shape: BoxShape.circle,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: sealColor,
          border: Border.all(
            color: const Color(0xFFF3DEC0).withValues(alpha: 0.45),
            width: 0.7,
          ),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Text(
                symbol,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: const Color(0xFFFFF6EB),
                  fontSize: (diameter * 0.44).clamp(8.0, 14.0),
                  height: 1.0,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StandardQrCodePainter extends CustomPainter {
  const _StandardQrCodePainter({
    required this.matrix,
    required this.moduleColor,
    required this.backgroundColor,
    required this.quietZoneModules,
    required this.roundedModules,
  });

  final QrCodeMatrix matrix;
  final Color moduleColor;
  final Color backgroundColor;
  final int quietZoneModules;
  final bool roundedModules;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final double side = math.min(size.width, size.height);
    final double offsetX = (size.width - side) * 0.5;
    final double offsetY = (size.height - side) * 0.5;

    final Paint bgPaint = Paint()..color = backgroundColor;
    canvas.drawRect(Offset.zero & size, bgPaint);

    final int gridSize = matrix.size;
    final double totalModules = (gridSize + quietZoneModules * 2).toDouble();
    final double cell = side / totalModules;
    final double originX = offsetX + quietZoneModules * cell;
    final double originY = offsetY + quietZoneModules * cell;

    final Paint darkPaint = Paint()
      ..color = moduleColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // 1. 绘制三个标准 7×7 定位符（高定微圆角，严格保持 7:5:3 模块比例）
    void drawFinder(int originRow, int originCol) {
      final double fx = originX + originCol * cell;
      final double fy = originY + originRow * cell;
      final double outerR = roundedModules ? cell * 0.95 : 0.0;
      final double midR = roundedModules ? cell * 0.62 : 0.0;
      final double coreR = roundedModules ? cell * 0.48 : 0.0;

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(fx, fy, cell * 7, cell * 7),
          Radius.circular(outerR),
        ),
        darkPaint,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(fx + cell, fy + cell, cell * 5, cell * 5),
          Radius.circular(midR),
        ),
        bgPaint,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(fx + cell * 2, fy + cell * 2, cell * 3, cell * 3),
          Radius.circular(coreR),
        ),
        darkPaint,
      );
    }

    drawFinder(0, 0);
    drawFinder(0, gridSize - 7);
    drawFinder(gridSize - 7, 0);

    // 2. 绘制其余所有深色数据与功能模块（单 Path 批绘制提升高版本帧率，矩形分支固定 0.06px 防亚像素白缝）
    final bool useRoundedModules = roundedModules && cell >= 2.2;
    final double moduleRadius = useRoundedModules ? (cell * 0.24) : 0.0;
    const double rectOverlap = 0.06;
    const double roundedOverlap = 0.08;
    final Path modulesPath = Path();
    for (int r = 0; r < gridSize; r++) {
      final double y = originY + r * cell;
      for (int c = 0; c < gridSize; c++) {
        if (matrix.isInFinderPattern(r, c)) continue;
        if (!matrix.moduleAt(r, c)) continue;
        final double x = originX + c * cell;
        if (useRoundedModules) {
          modulesPath.addRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, y, cell + roundedOverlap, cell + roundedOverlap),
              Radius.circular(moduleRadius),
            ),
          );
        } else {
          modulesPath.addRect(
            Rect.fromLTWH(x, y, cell + rectOverlap, cell + rectOverlap),
          );
        }
      }
    }
    canvas.drawPath(modulesPath, darkPaint);
  }

  @override
  bool shouldRepaint(covariant _StandardQrCodePainter oldDelegate) {
    if (identical(oldDelegate.matrix, matrix)) {
      return oldDelegate.moduleColor != moduleColor ||
          oldDelegate.backgroundColor != backgroundColor ||
          oldDelegate.quietZoneModules != quietZoneModules ||
          oldDelegate.roundedModules != roundedModules;
    }
    return oldDelegate.matrix.version != matrix.version ||
        oldDelegate.matrix.maskPattern != matrix.maskPattern ||
        oldDelegate.matrix.errorCorrectionLevel != matrix.errorCorrectionLevel ||
        oldDelegate.moduleColor != moduleColor ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.quietZoneModules != quietZoneModules ||
        oldDelegate.roundedModules != roundedModules ||
        !_sameModules(oldDelegate.matrix, matrix);
  }

  bool _sameModules(QrCodeMatrix a, QrCodeMatrix b) {
    if (a.size != b.size) return false;
    for (int r = 0; r < a.size; r++) {
      for (int c = 0; c < a.size; c++) {
        if (a.moduleAt(r, c) != b.moduleAt(r, c)) return false;
      }
    }
    return true;
  }
}
