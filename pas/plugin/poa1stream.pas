{ poa1, the zpaq-std plugin's codec: its stream and what its ZPAQL decoder
  (pas/plugin/zpaql/, poa1zpaql.inc) needs to read it.

  The stream: 4 bytes, then PoaPluginEncode's (the coder's bytes):
    0  the most channels of a Vorbis identification header in the file
    1  log2 of the largest block of one
    2  log2 of the H words the decoder takes for this file
    3  log2 of the M bytes
  The decoder sizes its per-channel arrays by 0 and 1; 2 and 3 are the
  query's $3 and $4 (ZS_QUERY_ZPAQL_ARGS), and are worked out here from
  the file as the decoder will allocate (poadec.zl: halloc), so that the
  ZPAQL never runs out of room on a file the plugin took.

  Poa1Encode refuses (False) a file poa1 does not take: not Ogg with a
  Vorbis stream (PoaPluginTakes), a Vorbis header that does not read, a
  number of more than 32 bits, or a decoder that would need more than
  2^POA1_MAX_PH words of H or 2^POA1_MAX_PM bytes of M (what zpaq 7.15 can
  give on 32 bits). }
unit poa1stream;

{$mode objfpc}{$H+}

interface

uses SysUtils, poaformat, poaogg, poavorbis, poavbmodel;

const
  POA1_HEADER = 4;
  POA1_MAX_PH = 26;
  POA1_MAX_PM = 28;

{$I poa1zpaql.inc}

function Poa1Encode(const a: TBytes; out stream: TBytes): Boolean;
function Poa1Args(const stream: TBytes): Int64;
function Poa1Decode(const stream: TBytes; size: QWord): TBytes;

implementation

const
  { poadec.zl's and vorbis.zl's record sizes }
  BK = 18; FLR = 15; RES = 8; MAP = 7; SREC = 5; CREC = 8; FLT = 4230;

function Log2Up(v: QWord): Integer;
begin
  Result := 0;
  while (QWord(1) shl Result) < v do Inc(Result);
end;

{ The heap words readsetup takes for a setup that read (vorbis.zl). }
function SetupWords(const s: TVorbisSetup): Int64;
var
  i, k: Integer;
  p: Int64;
begin
  Result := BK * Length(s.Books);
  for i := 0 to High(s.Books) do
    with s.Books[i] do
    begin
      Inc(Result, 2 * Int64(Entries) + 2 * Int64(Entries) + 66);
      if LookupType in [1, 2] then Inc(Result, LookupValues);
      if Grid then Inc(Result, 2 * LookupValues);
      if Length(Mass) > 0 then
      begin
        Inc(Result, Dims);
        p := 1;
        for k := 0 to Dims - 1 do
        begin
          p := p * LookupValues;
          Inc(Result, 2 * p);
        end;
      end;
    end;
  Inc(Result, FLR * Length(s.Floors));
  for i := 0 to High(s.Floors) do
    with s.Floors[i] do
      if FType = 0 then
        Inc(Result, Length(F0.Books))
      else
        Inc(Result, (F1.Partitions + 1) + 3 * (Length(F1.ClassDim) + 1) +
          (8 * Length(F1.ClassDim) + 8) + 65 + 3 * Length(F1.X));
  Inc(Result, RES * Length(s.Residues));
  for i := 0 to High(s.Residues) do
    with s.Residues[i] do
    begin
      Inc(Result, 9 * Classes);
      if Length(ClassMass) > 0 then
      begin
        Inc(Result, Length(ClassMass));
        p := 1;
        for k := 0 to High(ClassMass) do
        begin
          p := p * Classes;
          Inc(Result, 2 * p);
        end;
      end;
    end;
  Inc(Result, MAP * Length(s.Mappings));
  for i := 0 to High(s.Mappings) do
    with s.Mappings[i] do
      Inc(Result, 2 * CouplingSteps + s.Channels + 2 * Submaps);
  Inc(Result, 2 * Length(s.Modes));
end;

{ What the decoder will need for this file: the most channels and the
  largest block (log2) of its identification headers, and the heap words
  of its setups; False if a Vorbis header does not read (the decoder's
  room for it could not be known). }
function ScanSetups(const st: TStreams; out maxCh, b1Log: Integer; out words: Int64): Boolean;
var
  k, i: SizeInt;
  s: TVorbisSetup;
  pk: TBytes;
begin
  Result := False;
  maxCh := 1;
  b1Log := 6;
  words := 0;
  for k := 0 to High(st) do
  begin
    if st[k].Codec <> ocVorbis then Continue;
    s := Default(TVorbisSetup);
    for i := 0 to st[k].NPk - 1 do
    begin
      pk := st[k].Pk[i];
      if (Length(pk) = 0) or ((pk[0] and 1) = 0) then Continue;
      if pk[0] = 1 then
      begin
        s := Default(TVorbisSetup);
        if not VorbisReadIdent(pk, 0, Length(pk), s) then Exit;
        if s.Channels > maxCh then maxCh := s.Channels;
        while (1 shl b1Log) < s.Block1 do Inc(b1Log);
      end
      else if (pk[0] = 5) and s.HaveIdent then
      begin
        if not VorbisReadSetup(pk, 0, Length(pk), s) then Exit;
        VorbisMasses(s);
        Inc(words, SetupWords(s));
      end;
    end;
  end;
  Result := True;
end;

function Poa1Encode(const a: TBytes; out stream: TBytes): Boolean;
var
  body: TBytes;
  st: TStreams;
  maxCh, b1Log, tb, vtb, k: Integer;
  setupW, heap, cap: Int64;
  hlog, mlog: Integer;
begin
  Result := False;
  stream := nil;
  if PoaPluginTakes(a) <> 1 then Exit;
  st := PoaSplit(a);
  if not ScanSetups(st, maxCh, b1Log, setupW) then Exit;
  if not PoaPluginEncode(a, body) then Exit;
  { poadec.zl's halloc calls, in order }
  tb := TableBits(Length(a));
  vtb := tb;
  if vtb > 20 then vtb := 20;
  if vtb < 12 then vtb := 12;
  cap := Int64((1 shl b1Log) shr 1) * maxCh + 128;
  heap := Int64(4) shl tb;                                  { sideinit }
  heap := heap + (Int64(12) shl vtb) + (1 + 1024 * 33) + (1 + 16384 * 33) + (1 + 8192 * 33)
    + 8 * maxCh * cap + 8 * maxCh + 2 * maxCh * 66 + Int64(maxCh) * FLT;   { vminit }
  heap := heap + SREC * Length(st) + 1 + CREC * Length(st) + 1;
  for k := 0 to High(st) do heap := heap + 3 * Int64(st[k].NPk) + 1;
  heap := heap + setupW;
  heap := heap + Int64(maxCh) * (cap + 8);                  { a residue's classes (decres) }
  hlog := Log2Up(POA1_STATIC_WORDS + heap);
  mlog := Log2Up(QWord(4 + POA1_HEADER + Length(body)) + 2 * QWord(Length(a)));
  if (hlog > POA1_MAX_PH) or (mlog > POA1_MAX_PM) then Exit;
  SetLength(stream, POA1_HEADER + Length(body));
  stream[0] := maxCh;
  stream[1] := b1Log;
  stream[2] := hlog;
  stream[3] := mlog;
  if Length(body) > 0 then Move(body[0], stream[POA1_HEADER], Length(body));
  Result := True;
end;

function Poa1Args(const stream: TBytes): Int64;
begin
  if Length(stream) < POA1_HEADER then Exit(-1);
  if (stream[2] > POA1_MAX_PH) or (stream[3] > POA1_MAX_PM) then Exit(-1);
  Result := stream[2] or (Int64(stream[3]) shl 8);
end;

function Poa1Decode(const stream: TBytes; size: QWord): TBytes;
begin
  if Length(stream) < POA1_HEADER then raise EPoaFormat.Create('damaged stream (header)');
  Result := PoaPluginDecode(Copy(stream, POA1_HEADER, Length(stream) - POA1_HEADER), size);
end;

end.
