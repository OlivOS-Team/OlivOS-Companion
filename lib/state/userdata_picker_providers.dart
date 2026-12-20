import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/userdata_file_picker.dart';

typedef UserdataUploadFilesPicker = Future<List<XFile>> Function();
typedef UserdataSaveTargetPicker = Future<UserdataSaveTarget?> Function({
  required String suggestedName,
  required String mimeType,
  required List<String> extensions,
  required String typeLabel,
});

final userdataUploadFilesPickerProvider = Provider<UserdataUploadFilesPicker>(
  (ref) => pickUserdataUploadFiles,
);

final userdataSaveTargetPickerProvider = Provider<UserdataSaveTargetPicker>(
  (ref) => pickUserdataSaveTarget,
);
