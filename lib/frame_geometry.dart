/// Maps a pixel of the upright (display-oriented) image back to the raw
/// sensor image. [rotation] is the camera's sensor orientation in degrees
/// (0, 90, 180 or 270) and [srcW] / [srcH] are the raw image dimensions.
int sourceX(int u, int v, int rotation, int srcW, int srcH) {
  switch (rotation) {
    case 90:
      return v;
    case 180:
      return srcW - 1 - u;
    case 270:
      return srcW - 1 - v;
    default:
      return u;
  }
}

int sourceY(int u, int v, int rotation, int srcW, int srcH) {
  switch (rotation) {
    case 90:
      return srcH - 1 - u;
    case 180:
      return srcH - 1 - v;
    case 270:
      return u;
    default:
      return v;
  }
}

/// Size of the upright image for a raw image of [srcW] x [srcH].
({int width, int height}) uprightSize(int rotation, int srcW, int srcH) =>
    (rotation == 90 || rotation == 270)
    ? (width: srcH, height: srcW)
    : (width: srcW, height: srcH);
