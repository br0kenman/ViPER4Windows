/// Canonical short labels for the 11 C++ APO Control Room monitor modes
/// (`monitorMode` @ SharedParams offset 1236).
String monitorModeName(int mode) {
  return switch (mode) {
    0 => 'ST',
    1 => 'MONO',
    2 => 'SIDE',
    3 => 'SWAP',
    4 => 'L',
    5 => 'R',
    6 => 'ØR',
    7 => 'DIM',
    8 => 'LOW SOLO',
    9 => 'MID SOLO',
    10 => 'HIGH SOLO',
    _ => 'ST',
  };
}
