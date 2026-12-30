// Local-only Xapian integration pending distribution review. Handles own their
// databases, strings are borrowed for one call, and callers serialize access.
#include <xapian.h>
#include <cstdint>
#include <memory>
#include <string>

namespace {
enum Status { ok, missing, exists, corrupt, storage, invalid, memory, engine };

template<class Action>
int invoke(Action action) noexcept {
    try {
        action();
        return ok;
    } catch (const Xapian::DatabaseNotFoundError&) {
        return missing;
    } catch (const Xapian::DatabaseCreateError&) {
        return exists;
    } catch (const Xapian::DatabaseCorruptError&) {
        return corrupt;
    } catch (const Xapian::DatabaseError&) {
        return storage;
    } catch (const Xapian::QueryParserError&) {
        return invalid;
    } catch (const Xapian::InvalidArgumentError&) {
        return invalid;
    } catch (const std::bad_alloc&) {
        return memory;
    } catch (...) {
        return engine;
    }
}
}

extern "C" int quill_lex_create(const char* path, Xapian::WritableDatabase** out) noexcept {
    return invoke([&] {
        *out = new Xapian::WritableDatabase(path, Xapian::DB_CREATE | Xapian::DB_BACKEND_GLASS);
    });
}

extern "C" void quill_lex_discard(Xapian::WritableDatabase* db) noexcept {
    delete db;
}

extern "C" int quill_lex_add(Xapian::WritableDatabase* db, uint32_t key,
                             const char* text, size_t length) noexcept {
    return invoke([&] {
        Xapian::Document passage;
        Xapian::TermGenerator terms;
        terms.set_document(passage);
        terms.index_text(Xapian::Utf8Iterator(text, length));
        db->replace_document(key, passage);
    });
}

extern "C" int quill_lex_finish(Xapian::WritableDatabase* db, const char* path) noexcept {
    return invoke([&] {
        db->commit();
        db->compact(path, Xapian::DBCOMPACT_SINGLE_FILE | Xapian::DBCOMPACT_NO_RENUMBER);
    });
}

extern "C" int quill_lex_open(const char* path, Xapian::Database** out,
                              uint32_t* count, uint32_t* last) noexcept {
    return invoke([&] {
        auto db = std::make_unique<Xapian::Database>(path);
        *count = db->get_doccount();
        *last = db->get_lastdocid();
        *out = db.release();
    });
}

extern "C" void quill_lex_close(Xapian::Database* db) noexcept {
    delete db;
}

extern "C" int quill_lex_query(Xapian::Database* db, const char* text, size_t length,
                               uint32_t* keys, uint32_t limit, uint32_t* count) noexcept {
    return invoke([&] {
        Xapian::QueryParser parser;
        parser.set_database(*db);
        Xapian::Enquire search(*db);
        search.set_weighting_scheme(Xapian::BM25Weight());
        search.set_query(parser.parse_query(std::string(text, length), Xapian::QueryParser::FLAG_PHRASE));
        const auto hits = search.get_mset(0, limit);
        uint32_t i = 0;
        for (auto hit = hits.begin(); hit != hits.end(); ++hit) keys[i++] = *hit;
        *count = i;
    });
}
