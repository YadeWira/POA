{ Vorbis setup headers by their CRC32 (zlib's, over the whole packet), for
  the sounds of FMOD's FSB5 banks, which name theirs that way: the
  dictionary's (poaformat.PoaDictSetup), and the ones in poasetups.inc,
  which the dictionary does not have.

  Only the lookup knows the second kind. They are not in the .poa's
  dictionary, which is part of the format and does not change: a .poa made
  with one holds it, as it holds any setup, and every release that reads
  the format reads it. That costs about 2 KB a sound. }
unit poasetups;

{$I poa.inc}

interface

uses SysUtils;

{ False: not known }
function PoaSetupByCrc(crc: LongWord; out setup: TBytes): Boolean;

{ The ones of poasetups.inc, for the tests }
function PoaSetupCount: Integer;
function PoaSetupCrc(i: Integer): LongWord;

implementation

uses poaformat;

{$I poasetups.inc}

{ SETUP_PACKED: number of literals, they, length of a match, its distance
  back, until the bytes are all there; the numbers 7 bits a byte, low ones
  first. The matches reach into the dictionary, which goes before. }
procedure Unpack(upTo: SizeInt; const dict: TBytes; out buf: TBytes);
var p, q, n, d, i: SizeInt;
  function Num: SizeInt;
  var s: Integer;
  begin
    Result := 0; s := 0;
    repeat
      Result := Result or (SizeInt(SETUP_PACKED[p] and 127) shl s);
      Inc(s, 7); Inc(p);
    until SETUP_PACKED[p - 1] < 128;
  end;
begin
  buf := nil;
  SetLength(buf, Length(dict) + SETUP_BYTES);
  Move(dict[0], buf[0], Length(dict));
  q := Length(dict); p := 0;
  Inc(upTo, q);
  while q < upTo do
  begin
    n := Num;
    if n > 0 then Move(SETUP_PACKED[p], buf[q], n);
    Inc(p, n); Inc(q, n);
    n := Num;
    if n = 0 then Continue;
    d := Num;
    { it may reach into itself: a byte at a time }
    for i := 1 to n do begin buf[q] := buf[q - d]; Inc(q); end;
  end;
end;

function PoaSetupByCrc(crc: LongWord; out setup: TBytes): Boolean;
var i: Integer; at: SizeInt; buf, dict: TBytes;
begin
  if PoaDictSetup(crc, setup) then Exit(True);
  at := 0;
  for i := 0 to SETUP_COUNT - 1 do
  begin
    if SETUPS[i].crc = crc then
    begin
      dict := PoaDictBytes;
      Unpack(at + SETUPS[i].len, dict, buf);
      setup := Copy(buf, Length(dict) + at, SETUPS[i].len);
      Exit(True);
    end;
    Inc(at, SETUPS[i].len);
  end;
  Result := False;
end;

function PoaSetupCount: Integer;
begin
  Result := SETUP_COUNT;
end;

function PoaSetupCrc(i: Integer): LongWord;
begin
  Result := SETUPS[i].crc;
end;

end.
