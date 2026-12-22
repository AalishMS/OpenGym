// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'workout_plan.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class WorkoutPlanAdapter extends TypeAdapter<WorkoutPlan> {
  @override
  final typeId = 3;

  @override
  WorkoutPlan read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return WorkoutPlan(
      name: fields[0] as String,
      exercises: (fields[1] as List).cast<ExerciseTemplate>(),
      planColor: (fields[2] as num?)?.toInt(),
      id: fields[4] as String?,
      userId: fields[5] as String?,
      updatedAt: fields[6] as DateTime?,
      deletedAt: fields[7] as DateTime?,
      dirty: fields[8] as bool?,
      splitId: fields[9] as String?,
      position: (fields[10] as num?)?.toInt(),
      blockPrograms: (fields[11] as Map?)?.cast<String, dynamic>(),
    );
  }

  @override
  void write(BinaryWriter writer, WorkoutPlan obj) {
    writer
      ..writeByte(11)
      ..writeByte(0)
      ..write(obj.name)
      ..writeByte(1)
      ..write(obj.exercises)
      ..writeByte(2)
      ..write(obj.planColor)
      ..writeByte(4)
      ..write(obj.id)
      ..writeByte(5)
      ..write(obj.userId)
      ..writeByte(6)
      ..write(obj.updatedAt)
      ..writeByte(7)
      ..write(obj.deletedAt)
      ..writeByte(8)
      ..write(obj.dirty)
      ..writeByte(9)
      ..write(obj.splitId)
      ..writeByte(10)
      ..write(obj.position)
      ..writeByte(11)
      ..write(obj.blockPrograms);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkoutPlanAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
