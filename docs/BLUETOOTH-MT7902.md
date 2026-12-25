# Bluetooth MT7902 — estado e limitação BLE HID

Máquina: ASUS VivoBook 16X K3605ZF, macOS 26.7.3 (Tahoe).
Controlador: MediaTek MT7902, USB `13D3:3579`, transporte USB.

## O que funciona

- Firmware carrega (`AirportMtkBtFw` + `AirportMtkBtPatcher` + `BlueToolFixup`).
- Bluetooth clássico: A2DP/HFP (fones), teclado clássico.
- Pareamento BLE e reconexão de link.

## NVRAM necessário

`config.plist → NVRAM → Add`, GUID `7C436110-AB2A-4BBB-A880-FE41995C9F82`
(repita as chaves em `NVRAM → Delete` para o OpenCore reescrever a cada boot):

| Chave | Valor |
|---|---|
| `bluetoothExternalDongleFailed` | `00` |
| `bluetoothInternalControllerInfo` | 14 bytes `00` |

Sem elas o `bluetoothd` trata o MT7902 como módulo interno Broadcom e envia
comandos que o chip não entende.

## Mouse BLE mudo após reconectar (causa e correção, 2026-12-24)

Sintoma: o mouse Attack Shark X6 (BLE, `045E:0040`) conecta, aparece como
conectado, mas não move o cursor. Acontecia ao desligar/ligar ou trocar de
canal, e às vezes já na primeira conexão do boot.

Ao conectar, o mouse envia pedidos L2CAP *Connection Parameter Update Request*
(7,5 a 10 ms, latência 25 a 34, timeout 6 s). O `bluetoothd` recusa esses
pedidos quando já marcou o aparelho como HID (`don't allow LE
Connection(default) Parameter Override by Peer`) ou quando a latência passa de
30. Se todos forem recusados desde que o mouse foi ligado, ele não envia
movimento. Se um for aceito, envia.

Era uma corrida: quando a identificação como HID demorava, um pedido passava e
o mouse funcionava. É a explicação provável para ele "voltar" depois de um
reboot ou de uma passagem pelo 2.4 GHz.

| Captura (`~/mtk/bluetooth/captures/`) | Respostas | Mouse |
|---|---|---|
| `20261224-230832` (boot) | 2 recusas, depois 1 aceito | funcionou |
| `20261224-230954-muda` (desligar/ligar) | 8 recusas | mudo |
| `20261224-231050-voltou-24ghz` | 2 recusas, depois 1 aceito | funcionou |
| `20261224-231838-diag2` (com a correção) | 10 recusas trocadas por aceito | funcionou em 5 de 5 conexões |
| `20261224-233106-final1` (versão final) | 4 recusas trocadas por aceito | funcionou em 2 de 2 conexões |

Correção no `AirportMtkBtPatcher`: a resposta L2CAP `0x13` com resultado 1
(recusado), sempre um pacote bulk OUT de 14 bytes, sai para o controlador com
resultado 0 (aceito). `sysctl debug.mtkbt.connack` liga (1, padrão) ou desliga
(0) sem reboot. O contador `ack=` em `MtkBtPatch` mostra quantas foram
trocadas. O evento PHY falso também passou de 2M para 1M, porque o mouse não
anuncia 2M; isso sozinho não resolvia.

Limites do que foi medido: o controle com `connack=0` no mesmo kext não foi
feito, e só o X6 foi testado. O macOS não sabe que a resposta foi trocada e
continua usando os parâmetros dele (15 ms).

O kext em `EFI/OC/Kexts` já é a versão corrigida (`MtkBtPatchBuild` = `final1`).
Fonte: `patches/AirportMtkBtPatcher-2.2.1-k3605zf.patch`, sobre o commit
`3526eb7` de `Arxusion/AirportMtkWlan`; compila com
`bluetooth/build-bt-patcher-final.sh`. As capturas e o instalador
(`efi-teste.sh`) ficam só na máquina, em `~/mtk/bluetooth/`.

### Diagnóstico anterior (2026-11-22), descartado

As notas de novembro culpavam o cache GATT/HID do `bluetoothd`, que pularia a
leitura do Report Map (`0x0033`). Em 2026-12-24 o mouse ficou mudo mesmo com o
`0x0033` lido e todas as notificações assinadas.

### Firmware

O pacote Windows DCH
`Bluetooth_DCH_MediaTek_Z_V1.1043.2.545_44136_1` traz
`BT_RAM_CODE_MT7902_1_1_hdr.bin` build `20250630180943`, mais antigo que o da
EFI (`20250826211444`), então não há firmware novo para trocar.

## Versões — não atualize o Bluetooth

- **`AirportMtkWlan` / `AirportMtkBt` 2.2.1**: última versão com firmware
  `BT_RAM_CODE_MT7902_1_1_hdr.bin` e personality `13D3:3579`.
- **2.2.2** (21/11/2026): removeu o firmware MT7902 **e** a personality
  `13D3:3579`. Atualizar só o pacote de Bluetooth desliga o rádio.
- **`SimpleMtkBtFw`** (laobamac/upstream): só MT7921 (`0x7961`) e MT7922
  (`0x7922`). Não carrega no MT7902.

## Tentativa que falhou (registro)

Fork `SimpleMtkBtFw` PR #3 (`-smbtlefix`, eventos LE sintéticos) adaptado
para MT7902: firmware do `linux-firmware`, `case 0x7902` no `setupUsb`,
personality `13d3:3579`. O controlador subiu e os dois dispositivos BLE
conectaram, mas:

- teclado BLE nunca registrou `_HID_SERVICE_`;
- mouse criou `IOHIDUserDevice` e não entregou reports;
- `blueutil -p 0` passou a dar timeout (`Failed to switch bluetooth power
  off in 10 seconds`).

Resultado pior que o estado original. Revertido. Não repita sem uma correção
real no fluxo WMT/firmware.

## Recuperação sem reboot (paliativo, anterior à correção)

`tools/bt-recover.sh` reinicia o `bluetoothd` (pede senha de admin). Isso só
refaz a conexão e a corrida descrita acima: em 2026-11-22 o mouse voltou, em
2026-12-24 reconectou e continuou mudo.

## Watchdog (removido em 2026-12-24)

O `bt-hid-watchdog` reiniciava o `bluetoothd` quando o mouse ficava sem
tráfego. Com a correção no kext ele perdeu a função, e em 2026-12-24 às
23:10:41 reiniciou o `bluetoothd` com o mouse funcionando, só porque estava
parado. Os arquivos continuam no histórico do git (`1d1e0f1`).

## Alternativa sem o patch

Receptor 2.4 GHz do mouse (dongle USB), que não passa pelo Bluetooth.

## Verificação

```sh
system_profiler SPBluetoothDataType | head -12
ioreg -rc AirportMtkBtFw -l -w0 | grep '"fw_name"'
ioreg -c AppleUserHIDEventService -r -l -w0 | grep -A2 'X6 Mouse'
```

Se `fw_name` não for `BT_RAM_CODE_MT7902_1_1_hdr.bin`, o kext errado está na
EFI. Se `LastActivityTimestamp` não muda com o mouse em uso, confira `ack=` e
`MtkBtPatchBuild` com `ioreg -r -c IOUSBHostDevice -l -w0 | grep MtkBtPatch`.

## Referências

- `flxxxxddd/SimpleMtkBtFw` — issue #2, PR #3
- `OpenIntelWireless/IntelBluetoothFirmware` — PR #446
- `linux-firmware` — `mediatek/BT_RAM_CODE_MT7902_1_1_hdr.bin`
