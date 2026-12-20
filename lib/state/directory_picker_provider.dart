import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/directory_picker.dart';

final directoryPickerProvider = Provider<DirectoryPicker>(
  (ref) => pickDirectory,
);
