import 'dart:math' as math;

/// Immutable 3D vector for pure-Dart IMU calibration and frame projection.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class Vec3 {
  const Vec3(this.x, this.y, this.z);

  static const Vec3 zero = Vec3(0.0, 0.0, 0.0);
  static const Vec3 unitX = Vec3(1.0, 0.0, 0.0);
  static const Vec3 unitY = Vec3(0.0, 1.0, 0.0);
  static const Vec3 unitZ = Vec3(0.0, 0.0, 1.0);

  final double x;
  final double y;
  final double z;

  double get lengthSquared => x * x + y * y + z * z;
  double get length => math.sqrt(lengthSquared);

  Vec3 operator +(Vec3 other) => Vec3(x + other.x, y + other.y, z + other.z);
  Vec3 operator -(Vec3 other) => Vec3(x - other.x, y - other.y, z - other.z);
  Vec3 operator *(double scalar) => Vec3(x * scalar, y * scalar, z * scalar);
  Vec3 operator -() => Vec3(-x, -y, -z);

  double dot(Vec3 other) => x * other.x + y * other.y + z * other.z;

  Vec3 cross(Vec3 other) => Vec3(
    y * other.z - z * other.y,
    z * other.x - x * other.z,
    x * other.y - y * other.x,
  );

  /// Returns a unit-length copy, or [Vec3.zero] if magnitude is near zero.
  Vec3 normalized() {
    final len = length;
    if (len <= 1e-9 || !len.isFinite) return Vec3.zero;
    final inv = 1.0 / len;
    return Vec3(x * inv, y * inv, z * inv);
  }
}
