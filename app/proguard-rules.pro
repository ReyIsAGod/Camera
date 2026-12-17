# ZXing (QR/barcode decoding in scan mode) - keep its readers and binarizers, which are
# instantiated from MultiFormatReader based on the requested formats.
-keep class com.google.zxing.** { *; }
