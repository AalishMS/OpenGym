// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'set_template.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class SetTemplateAdapter extends TypeAdapter<SetTemplate> {
  @override
  final typeId = 5;

  @override
  SetTemplate read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return SetTemplate(
      reps: (fields[0] as num).toInt(),
      weight: (fields[1] as num).toDouble(),
      rpe: (fields[2] as num?)?.toInt(),
      repsMin: (fields[3] as num?)?.toInt(),
      repsMax: (fields[4] as num?)?.toInt(),
    );
  }

  @override
  void write(BinaryWriter writer, SetTemplate obj) {
    writer
      ..writeByte(5)
      ..writeByte(0)
      ..write(obj.reps)
      ..writeByte(1)
      ..write(obj.weight)
      ..writeByte(2)
      ..write(obj.rpe)
      ..writeByte(3)
      ..write(obj.repsMin)
      ..writeByte(4)
      ..write(obj.repsMax);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SetTemplateAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
