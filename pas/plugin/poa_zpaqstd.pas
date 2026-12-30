{ poa_zpaqstd: POA as a zpaq-std plugin for -sa / -sat / -sae (codecs for
  specific formats), on zpaq-std's plugin ABI 1 (compressors/plug/zs_codec.h
  in YadeWira/zpaq-std). Shaped as PPA's and PJA's.

    pas/plugin/build.sh <out dir>   -> poa.so, poa.dll (64 bits), poa32.dll

  zpaq-std looks for codecs/poa.so (codecs\poa.dll) next to its binary.

  One codec, poa1: an Ogg file with Vorbis audio (every other stream of it
  kept as bytes; no Opus, FLAC, Speex or Theora) as poa1's stream
  (poa1stream: POA's coder without its setup dictionary and its covers, what
  the ZPAQL decoder reads). Its name is frozen with that stream and its
  ZPAQL decoder: a new stream or a new decoder is a new name, and poa1
  stays here to read.

  Exported C functions:
  - zpaqstd_codecs_v1(i): poa1 at 0, NULL past it; zpaqstd_codec_v1: poa1.
    compress() gets a file's block (the file, and zpaq-std's list of
    fragments after it when the file is alone or the last of its group) and
    gives back poa1's stream: the bytes after the file's last page ride in
    it as a gap, so the fragments come back too. It does not verify the
    stream itself: zpaq-std decodes every block (-sa: with this plugin's
    decompress, -sat: also with the ZPAQL) and compares before writing it.
    A file poa1 does not take, or whose decoder would pass POA1_MAX_PH /
    POA1_MAX_PM, is refused (ZS_ERR_DATA), and zpaq-std compresses it as
    -m says. decompress() is PoaPluginDecode with zpaq-std's exact
    original size. data(ZS_DATA_ZPAQL_ARGS) is the ZPAQL decoder
    (poa1zpaql.inc, from pas/plugin/zpaql/ through tools/zpaql/
    gen_poadec.py), which every block carries so that any zpaq reads it
    without this plugin; its config is comp 0 0 $3 $4 0, H and M from
    query(ZS_QUERY_ZPAQL_ARGS) ($3 | $4 << 8, from the stream's header),
    and data(ZS_DATA_ZPAQL) is NULL, so that a zpaq-std that cannot fill
    $3 and $4 uses none. The decoder starts afresh after each segment, so
    query(ZS_QUERY_SEGMENTS) says 1: several files may share a block;
    query(ZS_QUERY_WEIGHT) is a file's size, query(ZS_QUERY_GROUP_WEIGHT)
    POA1_GROUP_WEIGHT. data(ZS_DATA_INFO) is the card zpaq-std shows.
  - zpaqstd_detect_v1: 1 if poa1 takes the file, 2 for an Ogg file it
    does not take (for +rcmd), 0 for anything else; by its bytes only. No
    global state: several threads may ask at once.
  - zpaqstd_threads_v1(n): accepted; poa1 codes a file with one thread.
  Levels: one stream, so one level (1).
  CONTRACT with zpaq-std: the library field starts with "poa1: POA stream,
  Vorbis" for as long as this codec writes and reads that stream. }
library poa_zpaqstd;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}cthreads,{$endif}{$ifdef windows}poaheap,{$endif}
  poalast, SysUtils, poaformat, poasysinfo, poa1stream;

const
  ZS_CODEC_ABI = 1;
  ZS_ERR_DATA = -1;
  ZS_ERR_MEMORY = -2;
  ZS_QUERY_ZPAQL_ARGS = 2;
  ZS_QUERY_SEGMENTS = 3;
  ZS_QUERY_WEIGHT = 4;
  ZS_QUERY_GROUP_WEIGHT = 5;
  ZS_DATA_ZPAQL = 2;
  ZS_DATA_INFO = 3;
  ZS_DATA_ZPAQL_ARGS = 4;
  MAX_BLOCK = SizeUInt(1) shl 30;
  POA1_LEVEL = 1;
  { a group of files in one block: at most this many bytes, so that a zpaq
    without the plugin decodes no block for much longer than one file
    (the ZPAQL extracts Vorbis at about 15 KB/s) }
  POA1_GROUP_WEIGHT = 4 shl 20;

type
  {$packrecords c}
  TBoundFn      = function(n: SizeUInt; level: LongInt): SizeUInt; cdecl;
  TCompressFn   = function(src: Pointer; n: SizeUInt; dst: Pointer; cap: SizeUInt;
                           level: LongInt): Int64; cdecl;
  TDecompressFn = function(src: Pointer; n: SizeUInt; dst: Pointer; cap: SizeUInt;
                           param: LongInt): Int64; cdecl;
  TQueryFn      = function(what: LongInt; src: Pointer; n: SizeUInt): Int64; cdecl;
  TDataFn       = function(what: LongInt; size: PSizeUInt): Pointer; cdecl;
  TZsCodec = record
    abi: LongInt;
    name: PChar;
    library_: PChar;
    min_level, max_level: LongInt;
    bound: TBoundFn;
    compress_: TCompressFn;
    decompress_: TDecompressFn;
    query: TQueryFn;
    data: TDataFn;
  end;
  PZsCodec = ^TZsCodec;
  {$packrecords default}

procedure zpaqstd_threads_v1(n: LongInt); cdecl;
begin
end;

function AsBytes(src: Pointer; n: SizeUInt): TBytes;
begin
  Result := nil;
  SetLength(Result, n);
  if n > 0 then Move(src^, Result[0], n);
end;

{ the stream is the file modelled; a file it does not make smaller is
  still a stream (zpaq-std keeps the block only if it wins) }
function CodecBound(n: SizeUInt; level: LongInt): SizeUInt; cdecl;
begin
  if n > MAX_BLOCK then Exit(0);
  Result := n + n div 2 + 65536;
end;

{ The ways in from zpaq-std's threads are the few lines after each Do...:
  ThreadReady (poalast) before anything that uses the thread's variables, a
  try, a string or a dynamic array. With no memory for them the run time
  ends the process }
function DoCompress(src: Pointer; n: SizeUInt; dst: Pointer; cap: SizeUInt): Int64;
var
  stream: TBytes;
begin
  if (n > MAX_BLOCK) or (src = nil) then Exit(ZS_ERR_DATA);
  try
    if not Poa1Encode(AsBytes(src, n), stream) then Exit(ZS_ERR_DATA);
    if SizeUInt(Length(stream)) > cap then Exit(ZS_ERR_DATA);
    if Length(stream) > 0 then Move(stream[0], dst^, Length(stream));
    Result := Length(stream);
  except
    on EOutOfMemory do Result := ZS_ERR_MEMORY;
    on Exception do Result := ZS_ERR_DATA;
  end;
end;

function CodecCompress(src: Pointer; n: SizeUInt; dst: Pointer; cap: SizeUInt; level: LongInt): Int64; cdecl;
begin
  if ThreadReady then Result := DoCompress(src, n, dst, cap) else Result := ZS_ERR_MEMORY;
end;

function DoDecompress(src: Pointer; n: SizeUInt; dst: Pointer; cap: SizeUInt): Int64;
var
  data: TBytes;
begin
  if (n > MAX_BLOCK) or (cap > MAX_BLOCK) or (src = nil) then Exit(ZS_ERR_DATA);
  try
    data := Poa1Decode(AsBytes(src, n), cap);
    if SizeUInt(Length(data)) <> cap then Exit(ZS_ERR_DATA);
    if Length(data) > 0 then Move(data[0], dst^, Length(data));
    Result := Length(data);
  except
    on EOutOfMemory do Result := ZS_ERR_MEMORY;
    on Exception do Result := ZS_ERR_DATA;
  end;
end;

function CodecDecompress(src: Pointer; n: SizeUInt; dst: Pointer; cap: SizeUInt; param: LongInt): Int64; cdecl;
begin
  if ThreadReady then Result := DoDecompress(src, n, dst, cap) else Result := ZS_ERR_MEMORY;
end;

function QueryArgs(src: Pointer): Int64;
begin
  try
    Result := Poa1Args(AsBytes(src, POA1_HEADER));
  except
    Result := -1;
  end;
end;

function CodecQuery(what: LongInt; src: Pointer; n: SizeUInt): Int64; cdecl;
begin
  Result := -1;
  case what of
    ZS_QUERY_SEGMENTS: Result := 1;
    ZS_QUERY_GROUP_WEIGHT: Result := POA1_GROUP_WEIGHT;
    ZS_QUERY_WEIGHT: Result := n;
    ZS_QUERY_ZPAQL_ARGS:
      if (src <> nil) and (n >= POA1_HEADER) and (n <= MAX_BLOCK) and ThreadReady then
        Result := QueryArgs(src);
  end;
end;

function Takes(src: Pointer; n: SizeUInt): Boolean;
begin
  try
    Result := PoaPluginTakes(AsBytes(src, n)) = 1;
  except
    Result := False;
  end;
end;

function zpaqstd_detect_v1(codecName: PChar; src: Pointer; n: SizeUInt): LongInt; cdecl;
var
  p: PByte;
begin
  Result := 0;
  if (codecName = nil) or (src = nil) or (n < 28) then Exit;
  if StrComp(codecName, 'poa1') <> 0 then Exit;
  p := src;
  if (p[0] <> Ord('O')) or (p[1] <> Ord('g')) or (p[2] <> Ord('g')) or (p[3] <> Ord('S')) then Exit;
  Result := 2;
  if n > MAX_BLOCK then Exit;
  if ThreadReady and Takes(src, n) then Result := 1;
end;

const
  POA1_INFO: AnsiString =
    'name=poa1'#10 +
    'version=' + POA_VERSION + ' (poa1 stream)'#10 +
    'author=Yade Bravo (YadeWira)'#10 +
    'repo=https://github.com/YadeWira/POA'#10 +
    'license=MIT'#10 +
    'commit=' + {$I %POA_COMMIT%} + #10 +
    'format=POA''s coder stream of an Ogg file with Vorbis audio: the pages rebuilt from the packets, ' +
    'each Vorbis audio packet read to its symbols and coded with POA''s model, the headers and other ' +
    'streams as bytes'#10 +
    'notes=lossless: the original rebuilt byte for byte; no Opus, FLAC, Speex or Theora (POA''s own ' +
    'format has them); ZPAQL config comp 0 0 $3 $4 0 (H and M from the query)'#10;

function CodecData(what: LongInt; size: PSizeUInt): Pointer; cdecl;
begin
  if what = ZS_DATA_ZPAQL_ARGS then
  begin
    if size <> nil then size^ := Length(POA1_ZPAQL) + 1;
    Exit(PAnsiChar(POA1_ZPAQL));
  end;
  if what = ZS_DATA_INFO then
  begin
    if size <> nil then size^ := Length(POA1_INFO);
    Exit(PAnsiChar(POA1_INFO));
  end;
  if size <> nil then size^ := 0;
  Result := nil;
end;

const
  ZsCodec: TZsCodec = (
    abi: ZS_CODEC_ABI;
    name: 'poa1';
    library_: 'poa1: POA stream, Vorbis (YadeWira/POA)';
    min_level: POA1_LEVEL;
    max_level: POA1_LEVEL;
    bound: @CodecBound;
    compress_: @CodecCompress;
    decompress_: @CodecDecompress;
    query: @CodecQuery;
    data: @CodecData
  );

function zpaqstd_codec_v1: PZsCodec; cdecl;
begin
  Result := @ZsCodec;
end;

function zpaqstd_codecs_v1(i: LongInt): PZsCodec; cdecl;
begin
  if i = 0 then Result := @ZsCodec else Result := nil;
end;

{$ifdef darwin}
exports
  zpaqstd_codec_v1 name '_zpaqstd_codec_v1',
  zpaqstd_codecs_v1 name '_zpaqstd_codecs_v1',
  zpaqstd_detect_v1 name '_zpaqstd_detect_v1',
  zpaqstd_threads_v1 name '_zpaqstd_threads_v1';
{$else}
exports
  zpaqstd_codec_v1 name 'zpaqstd_codec_v1',
  zpaqstd_codecs_v1 name 'zpaqstd_codecs_v1',
  zpaqstd_detect_v1 name 'zpaqstd_detect_v1',
  zpaqstd_threads_v1 name 'zpaqstd_threads_v1';
{$endif}

begin
  { zpaq-std's threads, which the runtime does not know of: what they share
    is counted with locks }
  IsMultiThread := True;
end.
