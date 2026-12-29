import Foundation

protocol FileStorage: Sendable {
    func save<Value: Encodable & Sendable>(_ value: Value, as name: String) async
    /// validates that `raw` decodes into `Value`, then saves the raw string
    /// throws the decoding error without writing anything if `raw` can't be decoded into `Value`.
    func save<Value: Decodable & Sendable>(raw: RawJSON, as name: String, decodingInto type: Value.Type) async throws
    func retrieve<Value: Decodable & Sendable>(_ name: String, as type: Value.Type) async -> Value?
    func retrieveRaw(_ name: String) async -> String?
    @discardableResult func append<Value: JSON>(_ newValue: Value, to name: String) async -> [Value]?
    @discardableResult func append<Value: JSON>(_ newValues: [Value], to name: String) async -> [Value]?
    @discardableResult func append<Value: JSON, T: Equatable & Sendable>(
        _ newValue: Value,
        to name: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable
    ) async -> [Value]?
    @discardableResult func append<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to name: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable
    ) async -> [Value]?
    @discardableResult func append<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to name: String,
        uniqByProj proj: @Sendable(Value) -> T
    ) async -> [Value]?

    @discardableResult func appendAndModify<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to file: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable,
        _ modify: @Sendable([Value]) -> [Value]
    ) async -> [Value]

    @discardableResult func modify<Value: JSON>(
        file: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]
    ) async -> [Value]

    /// `modify` for a write that must not be lost: a failed write throws.
    @discardableResult func modifyOrThrow<Value: JSON>(
        file: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]
    ) async throws -> [Value]

    @discardableResult func delete<Value: JSON>(
        file: String,
        as type: Value.Type,
        where shouldDelete: @Sendable(Value) -> Bool
    ) async -> (kept: [Value], deleted: [Value]?)

    @discardableResult func maybeModify<Value: JSON>(
        file: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]?
    ) async -> (Bool, [Value])

    // the callback function receives the currently stored data, and returns an updated list, with an additional Data value which is also returned from this function
    // for example, this can be used to append things to the dataset with a non-standard filter, and return the actually appended values
    @discardableResult func maybeModifyWithData<Value: JSON, Data: Sendable>(
        file: String,
        as _: Value.Type,
        _ modify: @Sendable([Value]) -> ([Value], data: Data)?
    ) async -> (Bool, [Value], data: Data?)

    func remove(_ name: String) async
    func rename(_ name: String, to newName: String) async

    func urlFor(file: String) async -> URL?
}

actor BaseFileStorage: FileStorage, Injectable {
    func save<Value: Encodable & Sendable>(_ value: Value, as name: String) {
        Signpost.measure("file.save", name) {
            if let value = value as? String, let data = value.data(using: .utf8) {
                // important - save strings without JSON encoding
                try? Disk.save(data, to: .documents, as: name)
            } else {
                try? Disk.save(value, to: .documents, as: name, encoder: JSONCoding.encoder)
            }
        }
    }

    func save<Value: Decodable & Sendable>(raw: RawJSON, as name: String, decodingInto _: Value.Type) throws {
        // validate first - nothing is written if the raw text can't be decoded into the expected model
        _ = try Value.decodeFrom(json: raw)
        save(raw, as: name)
    }

    func retrieve<Value: Decodable & Sendable>(_ name: String, as type: Value.Type) -> Value? {
        Signpost.measure("file.read", name) {
            try? Disk.retrieve(name, from: .documents, as: type, decoder: JSONCoding.decoder)
        }
    }

    func retrieveRaw(_ name: String) -> String? {
        Signpost.measure("file.read", name) {
            guard let data = try? Disk.retrieve(name, from: .documents, as: Data.self) else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        }
    }

    @discardableResult func append<Value: JSON>(_ newValue: Value, to name: String) async -> [Value]? {
        Signpost.measure("file.append", name) {
            try? Disk.append(newValue, to: name, in: .documents, decoder: JSONCoding.decoder, encoder: JSONCoding.encoder)
        }
    }

    @discardableResult func append<Value: JSON>(_ newValues: [Value], to name: String) async -> [Value]? {
        Signpost.measure("file.append", name) {
            try? Disk.append(newValues, to: name, in: .documents, decoder: JSONCoding.decoder, encoder: JSONCoding.encoder)
        }
    }

    @discardableResult func append<Value: JSON, T: Equatable & Sendable>(
        _ newValue: Value,
        to name: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable
    ) async -> [Value]? {
        await append([newValue], to: name, uniqBy: keyPath)
    }

    @discardableResult func append<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to name: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable
    ) async -> [Value]? {
        let values: [Value] = doRetrieve(from: name)
        let appended = Self.doAppend(newValues, existingValues: values, uniqBy: keyPath)
        save(appended, as: name)
        return appended
    }

    @discardableResult func append<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to name: String,
        uniqByProj proj: @Sendable(Value) -> T
    ) async -> [Value]? {
        let values: [Value] = doRetrieve(from: name)
        let appended = Self.doAppend(newValues, existingValues: values, uniqByProj: proj)
        save(appended, as: name)
        return appended
    }

    @discardableResult func delete<Value: JSON>(
        file: String,
        as _: Value.Type,
        where shouldDelete: @Sendable(Value) -> Bool
    ) async -> (kept: [Value], deleted: [Value]?) {
        let values: [Value] = doRetrieve(from: file)
        var kept: [Value] = []
        var deleted: [Value] = []
        for value in values {
            if shouldDelete(value) { deleted.append(value) } else { kept.append(value) }
        }
        if !deleted.isEmpty {
            save(kept, as: file)
            return (kept, deleted)
        }
        return (kept, nil)
    }

    @discardableResult func maybeModify<Value: JSON>(
        file: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]?
    ) async -> (Bool, [Value]) {
        let (didModify, currentData, _) = await maybeModifyWithData(file: file, as: type) {
            if let modified = modify($0) {
                return (modified, ())
            } else {
                return nil
            }
        }
        return (didModify, currentData)
    }

    @discardableResult func maybeModifyWithData<Value: JSON, Data: Sendable>(
        file: String,
        as _: Value.Type,
        _ modify: @Sendable([Value]) -> ([Value], data: Data)?
    ) async -> (Bool, [Value], data: Data?) {
        let values: [Value] = doRetrieve(from: file)
        if let (modified, data) = modify(values) {
            save(modified, as: file)
            return (true, modified, data: data)
        } else {
            return (false, values, data: nil)
        }
    }

    @discardableResult func modify<Value: JSON>(
        file: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]
    ) async -> [Value] {
        await maybeModify(file: file, as: type, modify).1
    }

    @discardableResult func modifyOrThrow<Value: JSON>(
        file: String,
        as _: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]
    ) throws -> [Value] {
        let modified = modify(doRetrieve(from: file))
        try Signpost.measure("file.save", file) {
            try Disk.save(modified, to: .documents, as: file, encoder: JSONCoding.encoder)
        }
        return modified
    }

    @discardableResult func appendAndModify<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to file: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable,
        _ modify: @Sendable([Value]) -> [Value]
    ) async -> [Value] {
        await self.modify(file: file, as: Value.self) { values in
            let appended = Self.doAppend(newValues, existingValues: values, uniqBy: keyPath)
            return modify(appended)
        }
    }

    func remove(_ name: String) {
        try? Disk.remove(name, from: .documents)
    }

    func rename(_ name: String, to newName: String) {
        try? Disk.rename(name, in: .documents, to: newName)
    }

    func urlFor(file: String) -> URL? {
        try? Disk.url(for: file, in: .documents)
    }

    // ---------

    private func doRetrieve<Value: JSON>(from name: String) -> [Value] {
        retrieve(name, as: [Value].self) ??
            retrieve(name, as: Value.self).map { [$0] } ??
            []
    }

    static func doAppend<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        existingValues: [Value],
        uniqBy keyPath: KeyPath<Value, T> & Sendable
    ) -> [Value] {
        var values = existingValues
        for newValue in newValues {
            if let index = values.firstIndex(where: { $0[keyPath: keyPath] == newValue[keyPath: keyPath] }) {
                values[index] = newValue
            } else {
                values.append(newValue)
            }
        }
        return values
    }

    static func doAppend<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        existingValues: [Value],
        uniqByProj proj: @Sendable(Value) -> T
    ) -> [Value] {
        var values = existingValues
        for newValue in newValues {
            if let index = values.firstIndex(where: { proj($0) == proj(newValue) }) {
                values[index] = newValue
            } else {
                values.append(newValue)
            }
        }
        return values
    }
}
