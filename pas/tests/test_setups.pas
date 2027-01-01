{ poasetups: every setup known by CRC32 has that CRC32 and is one POA
  reads; the dictionary's are still found; an unknown one is not. }
program test_setups;

{$I ../poa.inc}
{$R+}{$Q+}

uses SysUtils, poaformat, poasetups, poaogg, poavpk;

var checks, failures: Integer;

procedure Check(ok: Boolean; const what: string);
begin
  Inc(checks);
  if not ok then begin Inc(failures); WriteLn('FAIL: ', what); end;
end;

{$push}{$Q-}{$R-}
function Crc(const a: TBytes): LongWord;
var i, b: Integer;
begin
  Result := $FFFFFFFF;
  for i := 0 to High(a) do
  begin
    Result := Result xor a[i];
    for b := 1 to 8 do
      if Odd(Result) then Result := (Result shr 1) xor $EDB88320 else Result := Result shr 1;
  end;
  Result := not Result;
end;
{$pop}

procedure One(c: LongWord; const what: string);
var s, ogg: TBytes; pk: TPacketList; ch: Integer; ok: Boolean;
begin
  Check(PoaSetupByCrc(c, s), what + ': known');
  Check((Length(s) > 7) and (Crc(s) = c), what + ': its bytes');
  { which channels it is for only the sound says }
  pk := nil;
  SetLength(pk, 1);
  SetLength(pk[0], 1);
  pk[0][0] := 0;
  ok := False;
  for ch := 1 to 8 do ok := ok or VpkToOgg(ch, 48000, 256, 2048, s, pk, ogg);
  Check(ok, what + ': POA reads it');
end;

var i: Integer; s: TBytes;
begin
  for i := 0 to PoaSetupCount - 1 do
  begin
    One(PoaSetupCrc(i), IntToHex(PoaSetupCrc(i), 8));
    Check(not PoaDictSetup(PoaSetupCrc(i), s), IntToHex(PoaSetupCrc(i), 8) + ': not in the dictionary');
  end;
  { Unity's 24 kHz mono, which the dictionary does not have }
  One($6A5436BF, 'Unity 24 kHz mono');
  { two of the dictionary's }
  One($A4F666FC, '48 kHz stereo');
  One($2BA1A444, '48 kHz mono');
  Check(not PoaSetupByCrc($12345678, s), 'an unknown one');
  WriteLn(checks, ' checks, ', failures, ' failures');
  if failures > 0 then Halt(1);
end.
