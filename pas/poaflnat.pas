{ Native FLAC files (.flac): where their parts are.

  A native FLAC file is "fLaC", metadata blocks (the first is STREAMINFO)
  and frames one after the other, with nothing that says how long a frame
  is. FlacNativeSplit cuts one into packets, the ones an Ogg FLAC stream
  would have: the first is everything up to the end of STREAMINFO (an ID3v2
  tag some programs put in front included), then one for each metadata
  block, then one for each frame, whose end the frame reader (poaflac)
  finds by reading it, both its CRCs checked. Bytes that are neither (an
  ID3v1 tag at the end, a damaged frame) are packets as well: put together
  in order, the packets are always the file. }
unit poaflnat;

{$I poa.inc}
{$ifopt R-}{$fatal poaflnat: range checks ($R+) are mandatory}{$endif}
{$ifopt Q-}{$fatal poaflnat: overflow checks ($Q+) are mandatory}{$endif}

interface

uses SysUtils, poaflac;

const
  { the longest frame looked for, and the longest packet of other bytes }
  FLN_MAX_FRAME = 1 shl 24;
  FLN_MAX_RAW = 1 shl 24;

type
  TFlnCuts = array of SizeInt;

  { Where FlacNativeWalk got to; all zeros to start. The first fields of
    poafilter.c's ext_t. }
  TFlnWalk = record
    At, Want: SizeUInt;         { the next part; how many bytes to have before trying it again }
    Frames, MetaDone, Unused: LongInt;
  end;
  PFlnWalk = ^TFlnWalk;

{ The length of the first packet of P[0..n-1] ("fLaC" and STREAMINFO, after
  an ID3v2 tag or not), or 0 when it is not the start of a FLAC file. }
function FlacNativeStart(P: PByte; n: SizeInt): SizeInt;

{ The STREAMINFO of a first packet. }
function FlacNativeInfo(P: PByte; n: SizeInt; out I: TFlInfo): Boolean;

{ The end of every packet, the last one's the length of a; empty when a is
  not a FLAC file, or not one with a frame. metaEnd: how many of them are
  metadata, frames: how many are frames. }
function FlacNativeSplit(const a: TBytes; out metaEnd, frames: SizeInt): TFlnCuts;

{ The length of the FLAC file ("fLaC", no tag in front) that starts at
  P[0..n-1]: its metadata blocks and its frames, up to where the next bytes
  are not a frame. 0 when it is none or has no frame; -1 when n bytes are
  not enough to tell and there are more (not eof). w keeps where it got to
  between calls with more bytes each time. The answer does not depend on
  how the bytes came. }
function FlacNativeWalk(P: PByte; n: SizeInt; eof: Boolean; var w: TFlnWalk): SizeInt;

implementation

uses poafl6;

type
  { the reader wants a hook; where a frame ends needs none of its fields }
  TNoHook = class(TFlHook)
    procedure Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var V: Int64); override;
    procedure Res(C: TFlCoder; var V: Int64); override;
  end;

procedure TNoHook.Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var V: Int64);
begin
end;

procedure TNoHook.Res(C: TFlCoder; var V: Int64);
begin
end;

function FlacNativeStart(P: PByte; n: SizeInt): SizeInt;
var
  s: SizeInt;
begin
  Result := 0;
  s := 0;
  if (n >= 10) and (P[0] = Ord('I')) and (P[1] = Ord('D')) and (P[2] = Ord('3')) then
  begin
    if (P[6] or P[7] or P[8] or P[9]) and $80 <> 0 then Exit;
    s := 10 + ((SizeInt(P[6]) shl 21) or (SizeInt(P[7]) shl 14) or (SizeInt(P[8]) shl 7) or P[9]);
    if P[5] and $10 <> 0 then Inc(s, 10);       { the tag's footer }
  end;
  if n - s < 42 then Exit;
  P := P + s;
  if (P[0] <> Ord('f')) or (P[1] <> Ord('L')) or (P[2] <> Ord('a')) or (P[3] <> Ord('C')) then Exit;
  { STREAMINFO: type 0, 34 bytes }
  if (P[4] and $7F <> 0) or (P[5] <> 0) or (P[6] <> 0) or (P[7] <> 34) then Exit;
  Result := s + 42;
end;

function FlacNativeInfo(P: PByte; n: SizeInt; out I: TFlInfo): Boolean;
begin
  I := Default(TFlInfo);
  Result := (n >= 42) and FlacStreamInfo(P + (n - 34), I);
end;

function FlacNativeWalk(P: PByte; n: SizeInt; eof: Boolean; var w: TFlnWalk): SizeInt;
var
  at, len, m: SizeInt;
  info: TFlInfo;
  c: TFlCoder;
  h: TNoHook;
  more: Boolean;
begin
  if n < 42 then
    if eof then Exit(0) else Exit(-1);
  if (P[0] <> Ord('f')) or (FlacNativeStart(P, 42) <> 42) or not FlacNativeInfo(P, 42, info) then Exit(0);
  at := SizeInt(w.At);
  if at = 0 then
  begin
    at := 42;
    if P[4] and $80 <> 0 then w.MetaDone := 1;
  end;
  while w.MetaDone = 0 do
  begin
    w.At := SizeUInt(at);
    if n - at < 4 then
      if eof then Exit(0) else Exit(-1);
    if P[at] = $FF then begin w.MetaDone := 1; Break; end;
    len := (SizeInt(P[at + 1]) shl 16) or (SizeInt(P[at + 2]) shl 8) or P[at + 3];
    if n - at - 4 < len then
      if eof then Exit(0) else Exit(-1);
    if P[at] and $80 <> 0 then w.MetaDone := 1;
    Inc(at, 4 + len);
  end;
  w.At := SizeUInt(at);
  { a frame that did not fit is tried again with twice the bytes: read a
    few at a time, it would be read again for each }
  if not eof and (SizeUInt(n - at) < w.Want) then Exit(-1);
  h := TNoHook.Create;
  c := TFlCoder.Create(info);
  try
    c.Hook := h;
    repeat
      m := n - at;
      if m > FLN_MAX_FRAME then m := FLN_MAX_FRAME;
      more := not eof and (m < FLN_MAX_FRAME);
      if m < 6 then
      begin
        if more then begin w.Want := 6; Exit(-1); end;
        Break;
      end;
      if not FlacIsFrame(P + at, m) then Break;
      len := Fl6Span(P + at, m, info.Bps);
      if len = 0 then
      begin
        c.InitDecode(P + at, m);
        try
          c.Frame;
        except
          on EFlacOverrun do
          begin
            if more then begin w.Want := 2 * SizeUInt(m); Exit(-1); end;
            Break;
          end;
          on EFlac do Break;
        end;
        len := c.OutBytes;
      end;
      Inc(at, len);
      w.At := SizeUInt(at);
      w.Want := 0;
      if w.Frames < High(w.Frames) then Inc(w.Frames);
    until False;
  finally
    c.Free;
    h.Free;
  end;
  if w.Frames > 0 then Result := at else Result := 0;
end;

function FlacNativeSplit(const a: TBytes; out metaEnd, frames: SizeInt): TFlnCuts;
const
  MAX_MISSES = 4096;            { syncs that were no frame; past them, bytes }
var
  cnt, n, p, q, len, start: SizeInt;
  misses: Integer;
  last: Boolean;
  info: TFlInfo;
  c: TFlCoder;
  h: TNoHook;

  procedure Cut(e: SizeInt);
  begin
    if cnt >= Length(Result) then SetLength(Result, 2 * cnt + 64);
    Result[cnt] := e;
    Inc(cnt);
  end;

  procedure CutRaw(from, e: SizeInt);
  begin
    while e - from > FLN_MAX_RAW do begin Inc(from, FLN_MAX_RAW); Cut(from); end;
    if e > from then Cut(e);
  end;

  { the length of the frame at p, 0 when there is none }
  function FrameAt(p: SizeInt): SizeInt;
  var m: SizeInt;
  begin
    Result := 0;
    m := n - p;
    if m > FLN_MAX_FRAME then m := FLN_MAX_FRAME;
    if not FlacIsFrame(@a[p], m) then Exit;
    Result := Fl6Span(@a[p], m, info.Bps);
    if Result > 0 then Exit;
    try
      c.InitDecode(@a[p], m);
      c.Frame;
      Result := c.OutBytes;
    except
      on EFlac do Result := 0;
    end;
  end;

begin
  Result := nil;
  metaEnd := 0;
  frames := 0;
  cnt := 0;
  n := Length(a);
  if n = 0 then Exit;
  start := FlacNativeStart(@a[0], n);
  if start = 0 then Exit;
  if not FlacNativeInfo(@a[0], start, info) then Exit;
  Cut(start);
  p := start;
  last := a[start - 38] and $80 <> 0;
  while not last and (n - p >= 4) do
  begin
    if a[p] = $FF then Break;                   { no block type: a frame's sync }
    len := (SizeInt(a[p + 1]) shl 16) or (SizeInt(a[p + 2]) shl 8) or a[p + 3];
    if len > n - p - 4 then Break;
    last := a[p] and $80 <> 0;
    Inc(p, 4 + len);
    Cut(p);
  end;
  metaEnd := cnt;
  misses := 0;
  h := TNoHook.Create;
  c := TFlCoder.Create(info);
  try
    c.Hook := h;
    start := p;                                 { bytes from here to p are no frame }
    while p < n do
    begin
      len := 0;
      if misses < MAX_MISSES then len := FrameAt(p);
      if len > 0 then
      begin
        CutRaw(start, p);
        Inc(p, len);
        Cut(p);
        Inc(frames);
        start := p;
        Continue;
      end;
      { on to the next sync }
      if misses >= MAX_MISSES then Break;
      Inc(misses);
      q := p + 1;
      while (q < n) and not ((a[q] = $FF) and (n - q >= 6) and (a[q + 1] and $FC = $F8)) do Inc(q);
      p := q;
    end;
    CutRaw(start, n);
  finally
    c.Free;
    h.Free;
  end;
  if frames = 0 then cnt := 0;
  SetLength(Result, cnt);
end;

end.
