# Turnline privacy

Turnline runs an imported GGUF model on the iPhone. The app keeps the model and saved chat in its private on-device storage. It uses no app-operated server or analytics service. The app does not send messages or model files off the device.

Importing a model from a Files provider uses that provider's data-access rules. The imported model copy is excluded from device backups. The conversation may be included in the device's ordinary app-data backup, depending on its backup settings. Copying a message uses the system clipboard when the user requests it.

The chat menu can delete the stored chat or the model copy. Removing the app deletes its local app container. Clipboard and backup data can be managed through iOS.
