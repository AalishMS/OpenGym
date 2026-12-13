// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'exercise_template.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class ExerciseTemplateAdapter extends TypeAdapter<ExerciseTemplate> {
  @override
  final typeId = 2;

  @override
  ExerciseTemplate read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return ExerciseTemplate(
      name: fields[0] as String,
      exerciseId: fields[4] as String?,
      sets: (fields[1] as num).toInt(),
      setTargets: (fields[2] as List?)?.cast<SetTemplate>(),
      note: fields[3] as String?,
      prescription: fields[5] as String?,
      effort: fields[6] as String?,
      rest: fields[7] as String?,
      supersetGroup: fields[8] as String?,
      progression: (fields[9] as Map?)?.cast<String, dynamic>(),
      loadMode: fields[10] as String?,
    );
  }

  @override
  void write(BinaryWriter writer, ExerciseTemplate obj) {
    writer
      ..writeByte(11)
      ..writeByte(0)
      ..write(obj.name)
      ..writeByte(1)
      ..write(obj.sets)
      ..writeByte(2)
      ..write(obj.setTargets)
      ..writeByte(3)
      ..write(obj.note)
      ..writeByte(4)
      ..write(obj.exerciseId)
      ..writeByte(5)
      ..write(obj.prescription)
      ..writeByte(6)
      ..write(obj.effort)
      ..writeByte(7)
      ..write(obj.rest)
      ..writeByte(8)
      ..write(obj.supersetGroup)
      ..writeByte(9)
      ..write(obj.progression)
      ..writeByte(10)
      ..write(obj.loadMode);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExerciseTemplateAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
