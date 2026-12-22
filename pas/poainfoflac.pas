{ The info provider (poainfo) of native FLAC files.

  From their parts alone (poaflnat): the bytes before "fLaC" (an ID3v2
  tag), rate, channels and bits from STREAMINFO, how many metadata blocks
  and bytes, how many are pictures, the frames and the bytes that are
  neither. Nothing of what a block holds is shown. }
unit poainfoflac;

{$I poa.inc}
{$ifopt R-}{$fatal poainfoflac: range checks ($R+) are mandatory}{$endif}
{$ifopt Q-}{$fatal poainfoflac: overflow checks ($Q+) are mandatory}{$endif}

interface

uses SysUtils, poainfo;

function ProbeFlac(const d: TBytes): Boolean;
procedure DescribeFlac(const d: TBytes; n: TInfoNode);

implementation

uses poaflac, poaflnat;

function ProbeFlac(const d: TBytes): Boolean;
begin
  Result := (Length(d) > 0) and (FlacNativeStart(@d[0], Length(d)) > 0);
end;

procedure DescribeFlac(const d: TBytes; n: TInfoNode);
var
  cuts: TFlnCuts;
  metaEnd, frames, i, p, start, metaBytes, frameBytes, pictures, first: SizeInt;
  fi: TFlInfo;
begin
  start := FlacNativeStart(@d[0], Length(d));
  FlacNativeInfo(@d[0], start, fi);
  cuts := FlacNativeSplit(d, metaEnd, frames);
  n.Str('format', 'FLAC');
  n.Num('size', Length(d));
  n.Num('bytes_before', start - 42);
  n.Num('sample_rate', fi.Rate);
  n.Num('channels', fi.Channels);
  n.Num('bits_per_sample', fi.Bps);
  pictures := 0;
  metaBytes := start;
  frameBytes := 0;
  if Length(cuts) > 0 then
  begin
    p := cuts[0];
    for i := 1 to metaEnd - 1 do
    begin
      if d[p] and $7F = 6 then Inc(pictures);
      p := cuts[i];
    end;
    metaBytes := p;
    for i := metaEnd to High(cuts) do
    begin
      first := p;
      p := cuts[i];
      if FlacIsFrame(@d[first], p - first) then Inc(frameBytes, p - first);
    end;
  end
  else metaEnd := 1;
  n.Num('metadata_blocks', metaEnd);
  n.Num('metadata_bytes', metaBytes);
  n.Num('pictures', pictures);
  n.Num('frames', frames);
  n.Num('other_bytes', Length(d) - metaBytes - frameBytes);
end;

initialization
  RegisterInfoProvider('flac', @ProbeFlac, @DescribeFlac);
end.
