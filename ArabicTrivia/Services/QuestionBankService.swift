import Foundation
import Combine

/// الخدمة المركزية لإدارة بنك الأسئلة والتحميل والتوزيع والسحب حسب الفئات
public final class QuestionBankService: ObservableObject {
    public static let shared = QuestionBankService()
    
    @Published public private(set) var allQuestions: [Question] = []
    @Published public private(set) var questionsByCategory: [QuestionCategory: [Question]] = [:]
    @Published public private(set) var isLoaded: Bool = false
    @Published public private(set) var totalQuestionsCount: Int = 0
    
    private let tracker = UsedQuestionsTracker.shared
    private let queue = DispatchQueue(label: "com.sijal.questionBankQueue", attributes: .concurrent)
    private let clearedCategoriesKey = "sijal_cleared_categories"
    private let deletedQuestionsKey = "sijal_deleted_question_ids"
    
    private var clearedCategoryRawValues: Set<String> {
        get {
            Set(UserDefaults.standard.stringArray(forKey: clearedCategoriesKey) ?? [])
        }
        set {
            UserDefaults.standard.set(Array(newValue), forKey: clearedCategoriesKey)
        }
    }
    
    private var deletedQuestionIDs: Set<String> {
        get {
            Set(UserDefaults.standard.stringArray(forKey: deletedQuestionsKey) ?? [])
        }
        set {
            UserDefaults.standard.set(Array(newValue), forKey: deletedQuestionsKey)
        }
    }
    
    private init() {
        loadAllQuestions()
    }
    
    /// تحميل جميع الأسئلة من الحزم الأساسية والمستوردة
    public func loadAllQuestions() {
        queue.async(flags: .barrier) {
            var loadedList: [Question] = []
            var existingIDs: Set<String> = []
            
            // 1. تحميل الأسئلة من الحزمة المدمجة (Bundle)
            for category in QuestionCategory.allCases {
                if let url = Bundle.main.url(forResource: category.jsonFileName, withExtension: "json", subdirectory: "QuestionBank") ??
                             Bundle.main.url(forResource: category.jsonFileName, withExtension: "json") {
                    if let questions = self.decodeQuestions(from: url) {
                        for q in questions {
                            if !existingIDs.contains(q.id) {
                                existingIDs.insert(q.id)
                                loadedList.append(q)
                            }
                        }
                    }
                }
            }
            
            // 2. تحميل الأسئلة المستوردة من مجلد المستندات
            let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let importedFolder = documentsDir.appendingPathComponent("ImportedQuestions")
            if FileManager.default.fileExists(atPath: importedFolder.path) {
                if let files = try? FileManager.default.contentsOfDirectory(at: importedFolder, includingPropertiesForKeys: nil) {
                    for file in files where file.pathExtension == "json" {
                        if let questions = self.decodeQuestions(from: file) {
                            for q in questions {
                                if !existingIDs.contains(q.id) {
                                    existingIDs.insert(q.id)
                                    loadedList.append(q)
                                }
                            }
                        }
                    }
                }
            }
            
            // تصنيف الأسئلة (مع استثناء الفئات والأسئلة التي قام المستخدم بحذفها)
            let cleared = self.clearedCategoryRawValues
            let deletedIDs = self.deletedQuestionIDs
            var grouped: [QuestionCategory: [Question]] = [:]
            for cat in QuestionCategory.allCases {
                grouped[cat] = []
            }
            var filteredList: [Question] = []
            for q in loadedList where !cleared.contains(q.category.rawValue) && !deletedIDs.contains(q.id) {
                grouped[q.category, default: []].append(q)
                filteredList.append(q)
            }
            
            DispatchQueue.main.async {
                self.allQuestions = filteredList
                self.questionsByCategory = grouped
                self.totalQuestionsCount = filteredList.count
                self.isLoaded = true
            }
        }
    }
    
    private func decodeQuestions(from url: URL) -> [Question]? {
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode([Question].self, from: data)
        } catch {
            print("Error decoding questions from \(url.lastPathComponent): \(error)")
            return nil
        }
    }
    
    /// جلب سؤال غير مستخدم ولم يتم حجزه لخانات أخرى
    public func fetchQuestionForSlot(category: QuestionCategory, difficulty: DifficultyLevel, excludeIDs: Set<String> = []) -> Question? {
        queue.sync {
            let candidates = (questionsByCategory[category] ?? []).filter {
                $0.difficulty == difficulty && !tracker.isUsed(id: $0.id) && !excludeIDs.contains($0.id)
            }
            if let selected = candidates.shuffled().first {
                return selected
            }
            
            // إذا نفدت الأسئلة غير المستخدمة، نجلب أي سؤال من نفس الصعوبة لم يُحجز بعد في اللوحة الحالية
            let secondaryCandidates = (questionsByCategory[category] ?? []).filter {
                $0.difficulty == difficulty && !excludeIDs.contains($0.id)
            }
            if let selected = secondaryCandidates.shuffled().first {
                return selected
            }
            
            // احتياط عام للتصنيف
            let fallback = (questionsByCategory[category] ?? []).filter { !excludeIDs.contains($0.id) }
            return fallback.shuffled().first
        }
    }
    
    public func fetchQuestionById(_ id: String) -> Question? {
        queue.sync {
            allQuestions.first { $0.id == id }
        }
    }
    
    // MARK: - خاصية سحب الأسئلة مقسمة في فئاتها (Requirement 1)
    
    /// سحب وتصدير أسئلة تصنيف معين بصيغة JSON مقسمة ومنسقة
    public func exportCategoryJSON(category: QuestionCategory) -> String {
        let questions = questionsByCategory[category] ?? []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(questions), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "[]"
    }
    
    /// سحب وتصدير أسئلة تصنيف معين كنص مقروء ومقسم حسب درجات الصعوبة
    public func exportCategoryFormattedText(category: QuestionCategory) -> String {
        let questions = questionsByCategory[category] ?? []
        var text = "═══════════════════════════════════════\n"
        text += "📚 تصنيف: \(category.titleArabic)\n"
        text += "إجمالي الأسئلة: \(questions.count) سؤال\n"
        text += "═══════════════════════════════════════\n\n"
        
        for diff in DifficultyLevel.allCases {
            let diffQuestions = questions.filter { $0.difficulty == diff }
            if !diffQuestions.isEmpty {
                text += "─── [ \(diff.points) نقطة - \(diff.titleArabic) ] ───\n"
                for (index, q) in diffQuestions.enumerated() {
                    text += "\(index + 1). \(q.text)\n"
                    if let opts = q.options, !opts.isEmpty {
                        text += "   الخيارات: " + opts.joined(separator: " | ") + "\n"
                    }
                    text += "   الإجابة: \(q.answer)\n"
                    if let exp = q.explanation, !exp.isEmpty {
                        text += "   الشرح: \(exp)\n"
                    }
                    if let letter = q.letter {
                        text += "   الحرف: \(letter)\n"
                    }
                    text += "\n"
                }
            }
        }
        return text
    }
    
    /// سحب وتصدير كامل بنك الأسئلة مقسماً في فئاته (Categorized Dictionary JSON)
    public func exportAllCategorizedJSON() -> String {
        var dict: [String: [Question]] = [:]
        for (cat, list) in questionsByCategory {
            dict[cat.rawValue] = list
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(dict), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }
    
    /// عدد الأسئلة الكلية لتصنيف معين
    public func count(for category: QuestionCategory) -> Int {
        return questionsByCategory[category]?.count ?? 0
    }
    
    /// عدد الأسئلة المتاحة لتصنيف معين
    public func availableCount(for category: QuestionCategory) -> Int {
        guard let list = questionsByCategory[category] else { return 0 }
        let usedIDs = tracker.getAllUsedIDs()
        return list.filter { !usedIDs.contains($0.id) }.count
    }
    
    /// عدد الأسئلة المتاحة لقيمة صعوبة معينة داخل تصنيف
    public func availableCount(for category: QuestionCategory, difficulty: DifficultyLevel) -> Int {
        guard let list = questionsByCategory[category] else { return 0 }
        let usedIDs = tracker.getAllUsedIDs()
        return list.filter { $0.difficulty == difficulty && !usedIDs.contains($0.id) }.count
    }
    
    public var totalAvailableCount: Int {
        let usedIDs = tracker.getAllUsedIDs()
        return allQuestions.filter { !usedIDs.contains($0.id) }.count
    }
    
    /// إضافة أسئلة مستوردة مباشرة إلى الذاكرة
    public func appendImportedQuestions(_ newQuestions: [Question]) {
        queue.async(flags: .barrier) {
            var currentIDs = Set(self.allQuestions.map { $0.id })
            var added: [Question] = []
            
            for q in newQuestions {
                if !currentIDs.contains(q.id) {
                    currentIDs.insert(q.id)
                    added.append(q)
                }
            }
            
            let updatedList = self.allQuestions + added
            var grouped = self.questionsByCategory
            var cleared = self.clearedCategoryRawValues
            var deletedIDs = self.deletedQuestionIDs
            for q in added {
                grouped[q.category, default: []].append(q)
                cleared.remove(q.category.rawValue)
                deletedIDs.remove(q.id)
            }
            self.clearedCategoryRawValues = cleared
            self.deletedQuestionIDs = deletedIDs
            
            DispatchQueue.main.async {
                self.allQuestions = updatedList
                self.questionsByCategory = grouped
                self.totalQuestionsCount = updatedList.count
            }
        }
    }
    
    // MARK: - تصفير فئة معينة وسحب الأسئلة المستخدمة
    
    /// تصفير سجل الأسئلة المستخدمة لفئة معينة فقط لتعود متاحة للعب
    public func resetCategoryUsedHistory(for category: QuestionCategory) {
        let ids = (questionsByCategory[category] ?? []).map { $0.id }
        tracker.resetCategoryHistory(questionIDs: ids)
        objectWillChange.send()
    }
    
    /// حذف/تصفير جميع أسئلة فئة معينة من البنك
    public func clearQuestions(for category: QuestionCategory) {
        let ids = (questionsByCategory[category] ?? []).map { $0.id }
        tracker.resetCategoryHistory(questionIDs: ids)
        
        queue.async(flags: .barrier) {
            var cleared = self.clearedCategoryRawValues
            cleared.insert(category.rawValue)
            self.clearedCategoryRawValues = cleared
            
            let updatedList = self.allQuestions.filter { $0.category != category }
            var grouped = self.questionsByCategory
            grouped[category] = []
            
            DispatchQueue.main.async {
                self.allQuestions = updatedList
                self.questionsByCategory = grouped
                self.totalQuestionsCount = updatedList.count
            }
        }
    }
    
    /// استعادة الأسئلة المدمجة لفئة معينة بعد حذفها
    public func restoreBundledQuestions(for category: QuestionCategory) {
        var cleared = clearedCategoryRawValues
        cleared.remove(category.rawValue)
        clearedCategoryRawValues = cleared
        loadAllQuestions()
    }
    
    /// جميع الأسئلة التي ظهرت في الألعاب السابقة
    public func fetchUsedQuestions() -> [Question] {
        let usedIDs = tracker.getAllUsedIDs()
        return allQuestions.filter { usedIDs.contains($0.id) }
    }
    
    /// سحب الأسئلة التي ظهرت في الألعاب السابقة بصيغة JSON
    public func exportUsedQuestionsJSON() -> String {
        let usedList = fetchUsedQuestions()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(usedList), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "[]"
    }
    
    /// حفظ الأسئلة التي ظهرت في الألعاب السابقة كملف JSON للمشاركة
    public func exportUsedQuestionsFileURL() -> URL? {
        let jsonStr = exportUsedQuestionsJSON()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ALSAFAHEEN_Played_Questions.json")
        do {
            try jsonStr.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
    
    /// سحب الأسئلة التي ظهرت في الألعاب السابقة كنص منسق
    public func exportUsedQuestionsFormattedText() -> String {
        let usedList = fetchUsedQuestions()
        var text = "═══════════════════════════════════════\n"
        text += "🎮 الأسئلة التي ظهرت في الألعاب السابقة (\(usedList.count) سؤال)\n"
        text += "═══════════════════════════════════════\n\n"
        
        for cat in QuestionCategory.allCases {
            let catQuestions = usedList.filter { $0.category == cat }
            if !catQuestions.isEmpty {
                text += "📂 【 \(cat.titleArabic) 】 (\(catQuestions.count) سؤال)\n"
                for (index, q) in catQuestions.enumerated() {
                    text += "  \(index + 1). [\(q.difficulty.points) ن] \(q.text)\n"
                    text += "     الإجابة: \(q.answer)\n\n"
                }
            }
        }
        return text
    }
    
    // MARK: - التحكم الكامل في الأسئلة غير المستخدمة (سحب + حذف)
    
    /// جلب الأسئلة التي لم يتم استخدامها بعد (للبنك كاملاً أو لفئة محددة)
    public func fetchUnusedQuestions(for category: QuestionCategory? = nil) -> [Question] {
        let usedIDs = tracker.getAllUsedIDs()
        if let cat = category {
            return (questionsByCategory[cat] ?? []).filter { !usedIDs.contains($0.id) }
        }
        return allQuestions.filter { !usedIDs.contains($0.id) }
    }
    
    /// سحب الأسئلة غير المستخدمة بصيغة JSON
    public func exportUnusedQuestionsJSON(for category: QuestionCategory? = nil) -> String {
        let list = fetchUnusedQuestions(for: category)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(list), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "[]"
    }
    
    /// حفظ الأسئلة غير المستخدمة كملف JSON للمشاركة
    public func exportUnusedQuestionsFileURL(for category: QuestionCategory? = nil) -> URL? {
        let jsonStr = exportUnusedQuestionsJSON(for: category)
        let fileName = category != nil ? "ALSAFAHEEN_Unused_\(category!.rawValue).json" : "ALSAFAHEEN_Unused_Questions.json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try jsonStr.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
    
    /// سحب الأسئلة غير المستخدمة كنص منسق
    public func exportUnusedQuestionsFormattedText(for category: QuestionCategory? = nil) -> String {
        let list = fetchUnusedQuestions(for: category)
        var text = "═══════════════════════════════════════\n"
        text += "📝 الأسئلة غير المستخدمة (\(list.count) سؤال)\n"
        text += "═══════════════════════════════════════\n\n"
        
        let catsToShow = category != nil ? [category!] : QuestionCategory.allCases
        for cat in catsToShow {
            let catQuestions = list.filter { $0.category == cat }
            if !catQuestions.isEmpty {
                text += "📂 【 \(cat.titleArabic) 】 (\(catQuestions.count) سؤال)\n"
                for (index, q) in catQuestions.enumerated() {
                    text += "  \(index + 1). [\(q.difficulty.points) ن] \(q.text)\n"
                    text += "     الإجابة: \(q.answer)\n\n"
                }
            }
        }
        return text
    }
    
    /// حذف الأسئلة غير المستخدمة (من البنك كاملاً أو من فئة محددة)
    public func deleteUnusedQuestions(for category: QuestionCategory? = nil) {
        let usedIDs = tracker.getAllUsedIDs()
        queue.async(flags: .barrier) {
            var deleted = self.deletedQuestionIDs
            let toDelete: [Question]
            if let cat = category {
                toDelete = (self.questionsByCategory[cat] ?? []).filter { !usedIDs.contains($0.id) }
            } else {
                toDelete = self.allQuestions.filter { !usedIDs.contains($0.id) }
            }
            let removeSet = Set(toDelete.map { $0.id })
            deleted.formUnion(removeSet)
            self.deletedQuestionIDs = deleted
            
            let updatedList = self.allQuestions.filter { !removeSet.contains($0.id) }
            var grouped = self.questionsByCategory
            if let cat = category {
                grouped[cat] = (grouped[cat] ?? []).filter { !removeSet.contains($0.id) }
            } else {
                for cat in QuestionCategory.allCases {
                    grouped[cat] = (grouped[cat] ?? []).filter { !removeSet.contains($0.id) }
                }
            }
            
            DispatchQueue.main.async {
                self.allQuestions = updatedList
                self.questionsByCategory = grouped
                self.totalQuestionsCount = updatedList.count
            }
        }
    }
    
    /// حذف سؤال واحد محدد من البنك
    public func deleteQuestion(_ question: Question) {
        queue.async(flags: .barrier) {
            var deleted = self.deletedQuestionIDs
            deleted.insert(question.id)
            self.deletedQuestionIDs = deleted
            
            let updatedList = self.allQuestions.filter { $0.id != question.id }
            var grouped = self.questionsByCategory
            grouped[question.category] = (grouped[question.category] ?? []).filter { $0.id != question.id }
            
            DispatchQueue.main.async {
                self.allQuestions = updatedList
                self.questionsByCategory = grouped
                self.totalQuestionsCount = updatedList.count
            }
        }
    }
}
