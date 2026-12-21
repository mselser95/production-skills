# Root cause

The store cut keys to the column width without saying so. Two distinct references became one key. Fix merged: a key longer than the column is rejected. Keys within the width were stored exactly.
