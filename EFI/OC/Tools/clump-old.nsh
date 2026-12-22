@echo -off
cp \EFI\OC\config-old.plist \EFI\OC\config.plist
echo OLD: config atual (sem clump_size). Copiando config e reiniciando...
reset
