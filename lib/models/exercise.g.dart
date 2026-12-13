// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'exercise.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class ExerciseAdapter extends TypeAdapter<Exercise> {
  @override
  final typeId = 1;

  @override
  Exercise read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return Exercise(
      name: fields[0] as String,
      sets: (fields[1] as List).cast<Set>(),
      note: fields[2] as String?,
      exerciseId: fields[3] as String?,
      unperformed: (fields[4] as List?)?.cast<Set>(),
      supersetGroup: fields[5] as String?,
      adjustments: (fields[6] as Map?)?.cast<String, dynamic>(),
      loadMode: fields[7] as String?,
    );
  }

  @override
  void write(BinaryWriter writer, Exercise obj) {
    writer
      ..writeByte(8)
      ..writeByte(0)
      ..write(obj.name)
      ..writeByte(1)
      ..write(obj.sets)
      ..writeByte(2)
      ..write(obj.note)
      ..writeByte(3)
      ..write(obj.exerciseId)
      ..writeByte(4)
      ..write(obj.unperformed)
      ..writeByte(5)
      ..write(obj.supersetGroup)
      ..writeByte(6)
      ..write(obj.adjustments)
      ..writeByte(7)
      ..write(obj.loadMode);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExerciseAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
