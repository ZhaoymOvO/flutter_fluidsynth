import 'dart:io';
import 'dart:typed_data';

class TempoPoint {
  final int tick;
  final int microsecondsPerBeat;
  final double timeInSeconds;

  const TempoPoint({
    required this.tick,
    required this.microsecondsPerBeat,
    required this.timeInSeconds,
  });
}

class MidiFileInfo {
  final int division; // PPQ (ticks per quarter note)
  final List<TempoPoint> tempoPoints;
  final int format;
  final int trackCount;
  final int lastNoteTick;

  const MidiFileInfo({
    required this.division,
    required this.tempoPoints,
    required this.format,
    required this.trackCount,
    this.lastNoteTick = 0,
  });

  /// Returns an effective end tick that trims excessive trailing silence
  /// (e.g. empty End-of-Track padding) while preserving a short release tail.
  int effectiveEndTick(int fluidTotalTicks, {double tailSeconds = 0.8}) {
    if (lastNoteTick <= 0 || fluidTotalTicks <= 0) {
      return fluidTotalTicks;
    }
    final endWithTail = secondsToTick(tickToSeconds(lastNoteTick) + tailSeconds);
    return endWithTail < fluidTotalTicks ? endWithTail : fluidTotalTicks;
  }

  /// Converts a tick count to elapsed seconds accurately based on the tempo map
  double tickToSeconds(int tick) {
    if (tick <= 0 || division <= 0) return 0.0;
    if (tempoPoints.isEmpty) {
      // Default: 120 BPM = 500,000 microseconds per beat
      return (tick * 0.5) / division;
    }

    // Binary search or linear scan for the latest tempo point at or before `tick`
    TempoPoint current = tempoPoints.first;
    for (int i = 1; i < tempoPoints.length; i++) {
      if (tempoPoints[i].tick <= tick) {
        current = tempoPoints[i];
      } else {
        break;
      }
    }

    final deltaTicks = tick - current.tick;
    final additionalSeconds =
        (deltaTicks * current.microsecondsPerBeat) / (division * 1000000.0);
    return current.timeInSeconds + additionalSeconds;
  }

  /// Converts seconds to ticks
  int secondsToTick(double seconds) {
    if (seconds <= 0 || division <= 0) return 0;
    if (tempoPoints.isEmpty) {
      return (seconds * division / 0.5).round();
    }

    TempoPoint current = tempoPoints.first;
    for (int i = 1; i < tempoPoints.length; i++) {
      if (tempoPoints[i].timeInSeconds <= seconds) {
        current = tempoPoints[i];
      } else {
        break;
      }
    }

    final deltaSeconds = seconds - current.timeInSeconds;
    if (current.microsecondsPerBeat <= 0) return current.tick;
    final deltaTicks =
        (deltaSeconds * division * 1000000.0) / current.microsecondsPerBeat;
    return (current.tick + deltaTicks).round();
  }

  /// Parses a MIDI file from disk
  static Future<MidiFileInfo> parseFile(String filePath) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        return const MidiFileInfo(
          division: 480,
          tempoPoints: [],
          format: 1,
          trackCount: 1,
        );
      }
      final bytes = await file.readAsBytes();
      return parseBytes(bytes);
    } catch (_) {
      return const MidiFileInfo(
        division: 480,
        tempoPoints: [],
        format: 1,
        trackCount: 1,
      );
    }
  }

  /// Parses a MIDI file from raw bytes
  static MidiFileInfo parseBytes(Uint8List bytes) {
    if (bytes.length < 14) {
      return const MidiFileInfo(
        division: 480,
        tempoPoints: [],
        format: 1,
        trackCount: 1,
      );
    }

    // Header Chunk 'MThd'
    if (bytes[0] != 0x4D ||
        bytes[1] != 0x54 ||
        bytes[2] != 0x68 ||
        bytes[3] != 0x64) {
      return const MidiFileInfo(
        division: 480,
        tempoPoints: [],
        format: 1,
        trackCount: 1,
      );
    }

    final headerLen =
        (bytes[4] << 24) | (bytes[5] << 16) | (bytes[6] << 8) | bytes[7];
    final format = (bytes[8] << 8) | bytes[9];
    final tracks = (bytes[10] << 8) | bytes[11];
    int division = (bytes[12] << 8) | bytes[13];

    // Check if PPQ (bit 15 is 0) or SMPTE (bit 15 is 1)
    if ((division & 0x8000) != 0) {
      final fps = -(bytes[12].toSigned(8));
      final subFrames = bytes[13];
      division = fps * subFrames;
    }
    if (division <= 0) division = 480;

    final List<_RawTempoEvent> rawEvents = [];
    int lastNoteTick = 0;
    int offset = 8 + headerLen;
    int trackIndex = 0;

    while (offset + 8 <= bytes.length && trackIndex < tracks) {
      if (bytes[offset] == 0x4D &&
          bytes[offset + 1] == 0x54 &&
          bytes[offset + 2] == 0x72 &&
          bytes[offset + 3] == 0x6B) {
        // 'MTrk' chunk
        final trackLen =
            (bytes[offset + 4] << 24) |
            (bytes[offset + 5] << 16) |
            (bytes[offset + 6] << 8) |
            bytes[offset + 7];
        final trackEnd = (offset + 8 + trackLen).clamp(0, bytes.length);
        int ptr = offset + 8;
        int currentTick = 0;
        int runningStatus = 0;

        while (ptr < trackEnd) {
          // Read variable length delta time
          int delta = 0;
          while (ptr < trackEnd) {
            final b = bytes[ptr++];
            delta = (delta << 7) | (b & 0x7F);
            if ((b & 0x80) == 0) break;
          }
          currentTick += delta;

          if (ptr >= trackEnd) break;

          int status = bytes[ptr];
          if ((status & 0x80) != 0) {
            ptr++;
            if (status < 0xF0) {
              runningStatus = status;
            } else if (status <= 0xF7 || status == 0xFF) {
              // Meta, SysEx, and System Common messages cancel running status
              runningStatus = 0;
            }
            // System Real-time (0xF8-0xFE) preserves running status
          } else {
            status = runningStatus;
            if (status == 0) break;
          }

          if (status == 0xFF) {
            // Meta event
            if (ptr >= trackEnd) break;
            final metaType = bytes[ptr++];
            int metaLen = 0;
            while (ptr < trackEnd) {
              final b = bytes[ptr++];
              metaLen = (metaLen << 7) | (b & 0x7F);
              if ((b & 0x80) == 0) break;
            }

            if (metaType == 0x51 && metaLen == 3 && ptr + 3 <= trackEnd) {
              // Set Tempo: 3 bytes microseconds per quarter note
              final mpq =
                  (bytes[ptr] << 16) | (bytes[ptr + 1] << 8) | bytes[ptr + 2];
              if (mpq > 0) {
                rawEvents.add(_RawTempoEvent(currentTick, mpq));
              }
            }

            ptr += metaLen;
          } else if (status == 0xF0 || status == 0xF7) {
            // SysEx event
            int sysexLen = 0;
            while (ptr < trackEnd) {
              final b = bytes[ptr++];
              sysexLen = (sysexLen << 7) | (b & 0x7F);
              if ((b & 0x80) == 0) break;
            }
            ptr += sysexLen;
          } else if (status >= 0xF1 && status <= 0xFE) {
            // System Common and System Real-time events
            if (status == 0xF1 || status == 0xF3) {
              ptr += 1;
            } else if (status == 0xF2) {
              ptr += 2;
            }
            // 0xF4, 0xF5, 0xF6, and 0xF8-0xFE carry 0 data bytes
          } else {
            // Standard MIDI Channel Voice/Mode event
            final type = status & 0xF0;
            if (type == 0xC0 || type == 0xD0) {
              ptr += 1; // Program change, Channel pressure
            } else {
              if (type == 0x80 ||
                  type == 0x90 ||
                  (type == 0xB0 && ptr < trackEnd && bytes[ptr] == 64)) {
                if (currentTick > lastNoteTick) {
                  lastNoteTick = currentTick;
                }
              }
              ptr += 2; // Note on/off, Poly key pressure, CC, Pitch bend
            }
          }
        }
        offset = trackEnd;
        trackIndex++;
      } else {
        offset++;
      }
    }

    // Sort tempo events by tick
    rawEvents.sort((a, b) => a.tick.compareTo(b.tick));

    // Build timeline of TempoPoints
    final List<TempoPoint> points = [];
    int lastTick = 0;
    double accumulatedSeconds = 0.0;
    int currentMpq = 500000; // default 120 BPM

    if (rawEvents.isEmpty || rawEvents.first.tick > 0) {
      points.add(
        TempoPoint(
          tick: 0,
          microsecondsPerBeat: currentMpq,
          timeInSeconds: 0.0,
        ),
      );
    }

    for (var ev in rawEvents) {
      if (ev.tick > lastTick) {
        accumulatedSeconds +=
            ((ev.tick - lastTick) * currentMpq) / (division * 1000000.0);
        lastTick = ev.tick;
      }
      currentMpq = ev.microsecondsPerBeat;
      points.add(
        TempoPoint(
          tick: ev.tick,
          microsecondsPerBeat: currentMpq,
          timeInSeconds: accumulatedSeconds,
        ),
      );
    }

    return MidiFileInfo(
      division: division,
      tempoPoints: points,
      format: format,
      trackCount: tracks,
      lastNoteTick: lastNoteTick,
    );
  }
}

class _RawTempoEvent {
  final int tick;
  final int microsecondsPerBeat;
  _RawTempoEvent(this.tick, this.microsecondsPerBeat);
}
