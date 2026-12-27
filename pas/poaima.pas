{ IMA ADPCM without a container: the audio of FMOD's FSB5 banks, mode 7
  (blocks of 36 bytes a channel; poaima.h, in poacore.c, says how and codes
  them). A stream of its own, not a .poa:

    "POI" 1A | version 1 | channels | size (4 bytes, low first)
    | the first 8 bytes of the sound's BLAKE3 | the coder's bytes

  A later version of the model takes the next number; a number it does not
  know is EImaVersion. Integers only: the same bytes on every platform. }
unit poaima;

{$I poa.inc}

interface

uses SysUtils, poacm, poablake3;

const
  IMA_VERSION = 1;
  IMA_HEADER = 18;

type
  EImaVersion = class(Exception);

{ A sound's stream. False: not 1 or 2 channels, not blocks as those, or not
  made smaller. Not checked: the caller decodes it. }
function ImaEncode(const a: TBytes; channels: Integer; out c: TBytes): Boolean;
{ The size a stream says its sound has. Raises EPoaFormat (not a stream, or
  a size its bytes cannot give) and EImaVersion. }
function ImaSize(const c: TBytes): Int64;
{ The sound back, checked against its hash. Raises as ImaSize. }
function ImaDecode(const c: TBytes): TBytes;

implementation

type
  TImaModel = class
  private
    Buf, M: Pointer;
  public
    constructor Create;
    destructor Destroy; override;
  end;

function poa_im_size: Int64; cdecl; external;
procedure poa_im_init(m: Pointer); cdecl; external;
function poa_im_code(m: Pointer; var a: TArCore; b: PByte; n: Int64; ch: LongInt): LongInt; cdecl; external;

constructor TImaModel.Create;
begin
  inherited Create;
  Buf := AllocMem(poa_im_size() + 64);
  M := Align(Buf, 64);
  poa_im_init(M);
end;

destructor TImaModel.Destroy;
begin
  if Buf <> nil then FreeMem(Buf);
  inherited Destroy;
end;

{ headers as IMA's in three blocks of four, or more: anything else would be
  coded whole only to come out larger }
function LooksIma(const a: TBytes; channels: Integer): Boolean;
var
  p, step: SizeInt;
  i: Integer;
  n, good: Int64;
begin
  step := 36 * channels;
  n := 0;
  good := 0;
  p := 0;
  while p + step <= Length(a) do
  begin
    for i := 0 to channels - 1 do
    begin
      Inc(n);
      if (a[p + 4 * i + 2] <= 88) and (a[p + 4 * i + 3] = 0) then Inc(good);
    end;
    Inc(p, step);
  end;
  Result := (n > 0) and (good >= n - n div 4);
end;

function ImaEncode(const a: TBytes; channels: Integer; out c: TBytes): Boolean;
var
  m: TImaModel;
  ac: TArith;
  ar: TArCore;
  body: TBytes;
  h: THash16;
  i: Integer;
  whole: Boolean;
begin
  c := nil;
  if (channels < 1) or (channels > 2) or (Length(a) > High(LongInt)) then Exit(False);
  if not LooksIma(a, channels) then Exit(False);
  ac.InitEncode;
  m := TImaModel.Create;
  try
    { no more room than the sound takes, and what poaima.h wants free before
      each block: past it, nothing is gained }
    ac.ToC(ar, Length(a) + 320);
    if ar.Len > ar.Pos + Length(a) + 320 then ar.Len := ar.Pos + Length(a) + 320;
    whole := poa_im_code(m.M, ar, @a[0], Length(a), channels) <> 0;
  finally
    m.Free;
  end;
  if not whole then Exit(False);
  ac.FromC(ar);
  body := ac.Finish;
  ac.Buf := nil;
  if Length(body) + IMA_HEADER >= Length(a) then Exit(False);
  SetLength(c, IMA_HEADER + Length(body));
  c[0] := Ord('P'); c[1] := Ord('O'); c[2] := Ord('I'); c[3] := $1A;
  c[4] := IMA_VERSION;
  c[5] := channels;
  for i := 0 to 3 do c[6 + i] := (Length(a) shr (8 * i)) and 255;
  h := Blake3_128(a);
  for i := 0 to 7 do c[10 + i] := h[i];
  Move(body[0], c[IMA_HEADER], Length(body));
  Result := True;
end;

function ImaSize(const c: TBytes): Int64;
begin
  if (Length(c) < 5) or (c[0] <> Ord('P')) or (c[1] <> Ord('O')) or (c[2] <> Ord('I')) or (c[3] <> $1A) then
    raise EPoaFormat.Create('not an IMA ADPCM stream of POA');
  if c[4] > IMA_VERSION then raise EImaVersion.Create('a later version''s stream');
  if (Length(c) <= IMA_HEADER) or (c[4] < 1) or (c[5] < 1) or (c[5] > 2) then
    raise EPoaFormat.Create('damaged header');
  Result := c[6] or (Int64(c[7]) shl 8) or (Int64(c[8]) shl 16) or (Int64(c[9]) shl 24);
  { a block of 36 bytes takes 252 decisions of 1/1420 of a bit at the least }
  if (Result > High(LongInt)) or (Result > (Int64(Length(c)) + 8) * 2048) then
    raise EPoaFormat.Create('damaged header (size)');
end;

function ImaDecode(const c: TBytes): TBytes;
var
  m: TImaModel;
  ac: TArith;
  ar: TArCore;
  h: THash16;
  i: Integer;
  whole: Boolean;
begin
  Result := nil;
  SetLength(Result, ImaSize(c));
  if Length(Result) = 0 then raise EPoaFormat.Create('damaged header (size)');
  ac.InitDecode(c, IMA_HEADER);
  m := TImaModel.Create;
  try
    ac.ToC(ar, 0);
    whole := poa_im_code(m.M, ar, @Result[0], Length(Result), c[5]) <> 0;
  finally
    m.Free;
  end;
  if not whole then raise EPoaFormat.Create('damaged stream');
  h := Blake3_128(Result);
  for i := 0 to 7 do
    if h[i] <> c[10 + i] then raise EPoaFormat.Create('damaged: BLAKE3 differs');
end;

end.
