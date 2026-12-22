@echo -off
cp \EFI\OC\config-new.plist \EFI\OC\config.plist
echo NEW: clump_size=16. Copiando config e reiniciando...
reset
